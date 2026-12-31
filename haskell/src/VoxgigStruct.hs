-- Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.

{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE ViewPatterns #-}

-- |
-- Module      : VoxgigStruct
-- Copyright   : (c) 2025-2026 Voxgig Ltd.
-- License     : MIT
-- Maintainer  : richard.rodger\@voxgig.com
-- Stability   : experimental
--
-- Utilities for walking, merging, transforming, injecting into and validating
-- JSON-like data structures — the Haskell port of the canonical
-- @voxgig\/struct@ library (TypeScript @typescript\/src\/StructUtility.ts@).
--
-- Values are modelled by the 'Value' type. Like the canonical TypeScript (and
-- the OCaml \/ Rust ports) this port keeps @undefined@ ('VNoval') and JSON
-- @null@ ('VNull') distinct, so it mirrors the canonical logic directly.
--
-- The canonical algorithm mutates nodes in place and relies on
-- reference-stable nodes (shared references observed by 'walk', 'merge' and
-- 'inject'). Haskell has no mutable native collection, so a node carries an
-- 'Data.IORef.IORef' to its contents — lists are @'IORef' ['Value']@, maps an
-- @'IORef'@ of ordered key\/value pairs, the analog of OCaml's @ref@ or Rust's
-- @Rc\<RefCell\>@. A consequence is that __the whole API runs in 'IO'__: every
-- reader and mutator returns @IO@. Build nodes with 'jm' \/ 'jt', or by running
-- the 'transform' \/ 'inject' engines.
--
-- There are zero third-party runtime dependencies; the regex helper is the
-- in-tree @Vregex@ engine (an RE2 subset).
--
-- == Example
--
-- @
-- import VoxgigStruct
--
-- demo :: IO ()
-- demo = do
--   a <- 'jm' ['Str' \"a\", 'VNum' 1]; b <- 'jm' ['Str' \"b\", 'VNum' 2]; xs <- 'jt' [a, b]
--   putStrLn =<< 'stringify' =<< 'merge' xs            -- {a:1,b:2}
-- @
module VoxgigStruct where

import Control.Exception (Exception, evaluate, throwIO)
import Control.Monad (filterM, foldM, forM, forM_, when)
import qualified Data.Array as A
import Data.Bits (shiftL, shiftR, (.&.), (.|.))
import Data.Char (digitToInt, isDigit, isHexDigit, isOctDigit, isSpace, toLower, toUpper)
import Data.IORef
import Data.List (findIndex, intercalate, isInfixOf, isPrefixOf, sort)
import qualified Data.List as L
import qualified Data.Text as T
import Data.Maybe (fromMaybe)
import Numeric (showEFloat, showHex)
import System.IO.Unsafe (unsafePerformIO)
import System.Mem.StableName (makeStableName)
import Text.Printf (printf)
import Text.Read (readMaybe)
import qualified Vregex

import Prelude hiding (filter)

-- ---------------------------------------------------------------------------
-- Value model
-- ---------------------------------------------------------------------------

-- | The universal JSON-like value: scalars, mutable 'IORef'-backed nodes, functions and sentinels.
data Value
  = VNoval                          -- ^ canonical @undefined@ — property absent
  | VNull                           -- ^ JSON @null@
  | VBool !Bool                     -- ^ boolean
  | VNum !Double                    -- ^ number (integers are whole 'Double's)
  | VStr !T.Text                    -- ^ string
  | VList !(IORef [Value])          -- ^ list \/ array node (mutable, reference-stable)
  | VMap !(IORef [(T.Text, Value)]) -- ^ map \/ object node (ordered, mutable, reference-stable)
  | VFunc Injector                  -- ^ function (a custom injector)
  | VSentinel !String               -- ^ SKIP \/ DELETE marker, compared by tag

-- | A string 'Value' read or built as a 'String': matching unpacks the 'T.Text',
-- building packs it.
pattern Str :: String -> Value
pattern Str s <- VStr (T.unpack -> s)
  where Str s = VStr (T.pack s)

{-# COMPLETE VNoval, VNull, VBool, VNum, Str, VList, VMap, VFunc, VSentinel #-}

-- | A custom @$@-directive handler: injection state, value, key and parent to a result.
type Injector = Inj -> Value -> String -> Value -> IO Value
-- | A post-injection mutation hook (used by validation).
type ModifyFn = Value -> Value -> Value -> Inj -> IO ()

-- | Mutable injection state threaded through the inject\/transform\/validate engines.
data Inj = Inj
  { iMode :: IORef Int              -- ^ current pass (key-pre \/ key-post \/ value)
  , iFull :: IORef Bool             -- ^ whether the string is a whole-value injection
  , iKeyi :: IORef Int              -- ^ index of the current key among its siblings
  , iKeys :: IORef Value            -- ^ the sibling keys being iterated
  , iKey :: IORef Value             -- ^ the current key
  , iIval :: IORef Value            -- ^ the current (injected) value
  , iParent :: IORef Value          -- ^ the parent node of the current value
  , iPath :: IORef Value            -- ^ path from the root to the current value
  , iNodes :: IORef Value           -- ^ ancestor nodes along the current path
  , iHandler :: IORef Injector      -- ^ the active @$@-directive handler
  , iErrs :: IORef Value            -- ^ accumulated validation errors
  , iMeta :: IORef Value            -- ^ caller metadata bag
  , iDparent :: IORef Value         -- ^ parent within the data store
  , iDpath :: IORef Value           -- ^ path within the data store
  , iBase :: IORef Value            -- ^ base name for @$@ lookups
  , iModify :: IORef (Maybe ModifyFn) -- ^ post-injection mutation hook
  , iPrior :: IORef (Maybe Inj)     -- ^ the enclosing injection state, if any
  , iExtra :: IORef Value           -- ^ extra store merged into lookups
  , iNamed :: IORef Bool            -- ^ whether the current map node names keys of its own (not @$@ commands)
  }

-- | The loose @Partial<Injection>@ record the public API accepts.
data InjDef = InjDef
  { dMeta :: Value                  -- ^ caller metadata bag
  , dExtra :: Value                 -- ^ extra store merged into lookups
  , dErrs :: Value                  -- ^ collector for validation errors
  , dModify :: Maybe ModifyFn       -- ^ post-injection mutation hook
  , dHandler :: Maybe Injector      -- ^ custom @$@-directive handler
  , dBase :: Value                  -- ^ base name for @$@ lookups
  , dDparent :: Value               -- ^ parent within the data store
  , dDpath :: Value                 -- ^ path within the data store
  , dKey :: Value                   -- ^ the current key
  }

-- | How callers pass injection state: 'INone', a caller 'InjDef', or a live 'Inj'.
data InjArg = IInj Inj | IDef InjDef | INone

-- | The exception thrown on an unrecoverable structure error.
newtype StructError = StructError String
instance Show StructError where show (StructError m) = m
instance Exception StructError

-- ---------------------------------------------------------------------------
-- Constants
-- ---------------------------------------------------------------------------

-- | Injection-mode bitmask flags: the key-prefix, key-postfix and value passes.
m_keypre, m_keypost, m_val :: Int
m_keypre = 1
m_keypost = 2
m_val = 4

-- | Dollar-directive name constants (@$KEY@, @$TOP@, @$ERRS@, @$SPEC@ ...) the engines recognise.
s_dkey, s_banno, s_dtop, s_derrs, s_dspec, s_bexact, s_bval, s_bkey, s_bopen :: String
s_dkey = "$KEY"
s_banno = "`$ANNO`"
s_dtop = "$TOP"
s_derrs = "$ERRS"
s_dspec = "$SPEC"
s_bexact = "`$EXACT`"
s_bval = "`$VAL`"
s_bkey = "`$KEY`"
s_bopen = "`$OPEN`"

-- | Single-token syntax constants: empty, backtick, @$@, dot, colon, slash, the literal @"KEY"@ and the @": "@ path separator.
s_mt, s_bt, s_ds, s_dt, s_cn, s_fs, s_key, s_viz, s_funcviz :: String
s_mt = ""
s_bt = "`"
s_ds = "$"
s_dt = "."
s_cn = ":"
s_fs = "/"
s_key = "KEY"
s_viz = ": "
s_funcviz = "<function>"

-- | Canonical type-name string constants (@"string"@, @"object"@, @"list"@, @"map"@, @"nil"@, @"null"@).
s_string, s_object, s_list, s_map, s_nil, s_null :: String
s_string = "string"
s_object = "object"
s_list = "list"
s_map = "map"
s_nil = "nil"
s_null = "null"

-- | The U+2A2F cross mark used in 'select' error messages.
cross :: String
cross = "\10799"  -- U+2A2F vector cross product (select error messages)

-- | Type-tag bitmask constants (part 1): the wildcard and scalar leaf types.
t_any, t_noval, t_boolean, t_decimal, t_integer, t_number, t_string :: Int
-- | Type-tag bitmask constants (part 2): function, null and the composite @list@/@map@/@node@/@scalar@ groups.
t_function, t_null, t_list, t_map, t_instance, t_scalar, t_node :: Int
t_any = 0x7FFFFFFF
t_noval = 0x40000000
t_boolean = 0x20000000
t_decimal = 0x10000000
t_integer = 0x08000000
t_number = 0x04000000
t_string = 0x02000000
t_function = 0x01000000
t_null = 0x00400000
t_list = 0x00004000
t_map = 0x00002000
t_instance = 0x00001000
t_scalar = 0x00000080
t_node = 0x00000040

-- | Ordered table mapping type-tag indices to their canonical type names.
typenameTbl :: [String]
typenameTbl =
  [ "any", "nil", "boolean", "decimal", "integer", "number", "string", "function"
  , "symbol", "null", "", "", "", "", "", "", "", "list", "map", "instance"
  , "", "", "", "", "scalar", "node" ]

-- | The SKIP and DELETE sentinel values (compared by tag via 'is_skip' \/ 'is_delete').
skip, delete :: Value
skip = VSentinel "skip"
delete = VSentinel "delete"

-- | Maximum recursion depth for 'walk' and the engines (32).
maxdepth :: Int
maxdepth = 32

-- | The condensed-structure format version 'iscondensed' accepts.
condense_version :: Double
condense_version = 1

-- | Node encoding kinds: the first element of every entry in a condensed node table.
condense_map, condense_list, condense_str, condense_num, condense_true, condense_false, condense_null :: Double
condense_map = 0
condense_list = 1
condense_str = 2
condense_num = 3
condense_true = 4
condense_false = 5
condense_null = 6

-- | The field names of a condensed structure.
s_condense, s_condsym, s_condnode, s_condroot :: String
s_condense = "$condense"
s_condsym = "sym"
s_condnode = "node"
s_condroot = "root"

-- | The message of the error a write to a condensed structure raises.
s_condimmutable :: String
s_condimmutable = "struct: condensed structures are immutable - expand() first, then modify the copy"

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------

-- | Build a fresh list node from the given elements.
mkList :: [Value] -> IO Value
mkList xs = VList <$> newIORef xs

-- | Build a fresh map node from the given key\/value pairs (insertion order preserved).
mkMap :: [(String, Value)] -> IO Value
mkMap es = VMap <$> newIORef [(T.pack k, v) | (k, v) <- es]

-- | A fresh empty list node.
emptyList :: IO Value
emptyList = mkList []

-- | A fresh empty map node.
emptyMap :: IO Value
emptyMap = mkMap []

-- | Wrap an 'Int' as a numeric 'Value'.
vint :: Int -> Value
vint i = VNum (fromIntegral i)

-- | Read the elements of a list node (@[]@ for non-lists).
listItems :: Value -> IO [Value]
listItems (VList r) = readIORef r
listItems _ = return []

-- | The entries of a map node's contents, with the keys as 'String's.
readMap :: IORef [(T.Text, Value)] -> IO [(String, Value)]
readMap m = map (\(k, v) -> (T.unpack k, v)) <$> readIORef m

-- | Read the key\/value entries of a map node (@[]@ for non-maps).
mapEntries :: Value -> IO [(String, Value)]
mapEntries (VMap m) = readMap m
mapEntries _ = return []

-- | True for 'VNoval' (canonical @undefined@).
isNoval :: Value -> Bool
isNoval VNoval = True
isNoval _ = False

-- | True for 'VNoval' or 'VNull' — the "no value" test shared by the readers.
isNullish :: Value -> Bool
isNullish VNoval = True
isNullish VNull = True
isNullish _ = False

-- | True for the SKIP sentinel.
is_skip :: Value -> Bool
is_skip (VSentinel "skip") = True
is_skip _ = False

-- | True for the DELETE sentinel.
is_delete :: Value -> Bool
is_delete (VSentinel "delete") = True
is_delete _ = False

-- | True when the value is a string equal to the given text.
vStrEq :: Value -> String -> Bool
vStrEq (Str s) t = s == t
vStrEq _ _ = False

-- | JavaScript-style truthiness of a value.
vIsTrue :: Value -> Bool
vIsTrue (VBool True) = True
vIsTrue _ = False

-- | True for a string value.
isStr :: Value -> Bool
isStr (Str _) = True
isStr _ = False

-- | Parse a string as an 'Int', or 'Nothing'.
readIntOpt :: String -> Maybe Int
readIntOpt s = readMaybe (dropPlus s)
  where dropPlus ('+':r) = r
        dropPlus x = x

-- | Return the list with the element at the given index replaced.
setAt :: Int -> a -> [a] -> [a]
setAt i v xs = [if j == i then v else x | (j, x) <- zip [0 ..] xs]

-- | Insert or update a key in an association list, keeping insertion order.
opPut :: Eq k => k -> Value -> [(k, Value)] -> [(k, Value)]
opPut k v es =
  if any ((== k) . fst) es
    then map (\(k', v') -> if k' == k then (k, v) else (k', v')) es
    else es ++ [(k, v)]

-- | Remove a key from an association list.
opDel :: Eq k => k -> [(k, Value)] -> [(k, Value)]
opDel k = L.filter ((/= k) . fst)

-- | Monadic 'any': True when the predicate holds for some element.
anyM :: (a -> IO Bool) -> [a] -> IO Bool
anyM _ [] = return False
anyM f (x:xs) = do b <- f x; if b then return True else anyM f xs

-- | Short-circuiting monadic conjunction of a list of @IO Bool@s.
andM :: [IO Bool] -> IO Bool
andM [] = return True
andM (m:ms) = do b <- m; if b then andM ms else return False

-- | True when a 'Double' holds an exact integer value.
isIntegerF :: Double -> Bool
isIntegerF n = not (isNaN n) && not (isInfinite n) && n == fromIntegral (truncate n :: Integer)

-- | Render a 'Double' as JavaScript @String(n)@ does (integral values drop the trailing @.0@).
numToString :: Double -> String
numToString n
  | isNaN n = "NaN"
  | isInfinite n = if n > 0 then "Infinity" else "-Infinity"
  | isIntegerF n && abs n < 1e16 = show (truncate n :: Integer)
  | n < 0 = '-' : numToString (negate n)
  | len <= point && point <= 21 = digs ++ replicate (point - len) '0'
  | 0 < point && point <= 21 = take point digs ++ "." ++ drop point digs
  | -6 < point && point <= 0 = "0." ++ replicate (negate point) '0' ++ digs
  | otherwise =
      take 1 digs ++ (if len > 1 then '.' : drop 1 digs else "")
        ++ (if point > 0 then "e+" else "e-") ++ show (abs (point - 1))
  where
    -- The fewest digits that read back as n, laid out as JavaScript lays them out.
    shortest = fromMaybe (show n) (L.find (\s -> readMaybe s == Just n) [showEFloat (Just p) n "" | p <- [0 .. 16]])
    (mant, expo) = break (== 'e') shortest
    digs = L.dropWhileEnd (== '0') (L.filter (/= '.') mant)
    point = 1 + fromMaybe 0 (readMaybe (drop 1 expo)) :: Int
    len = length digs

-- | Render @floor n@ as a JavaScript-style number string.
floorNumStr :: Double -> String
floorNumStr n = numToString (fromIntegral (floor n :: Integer))

-- JS `'' + v` / String(v) for keys and concatenation.
-- | JavaScript @String(v)@ for any value (in 'IO' because nodes are read).
jsString :: Value -> IO String
jsString v = case v of
  VNoval -> return "undefined"
  VNull -> return "null"
  VBool b -> return (if b then "true" else "false")
  VNum n -> return (numToString n)
  Str s -> return s
  VFunc _ -> return "function"
  VSentinel s -> return s
  VMap _ -> return "[object Object]"
  VList r -> do
    elems <- readIORef r
    parts <- mapM (\x -> case x of VNoval -> return ""; VNull -> return ""; _ -> jsString x) elems
    return (intercalate "," parts)

-- pure String(v) for scalar values (the node cases never reach here)
-- | Pure @String(v)@ for scalar values (node cases never reach here).
jsstrPure :: Value -> String
jsstrPure v = case v of
  VNoval -> "undefined"
  VNull -> "null"
  VBool b -> if b then "true" else "false"
  VNum n -> numToString n
  Str s -> s
  VFunc _ -> "function"
  VSentinel s -> s
  _ -> ""

-- | A canonical integer key, as @String(n)@ prints one: @0@, or digits with no
-- leading zero after an optional minus.
isCanonIndex :: String -> Bool
isCanonIndex s = case s of
  "0" -> True
  ('-':c:rest) -> digits c rest
  (c:rest) -> digits c rest
  [] -> False
  where digits c rest = c >= '1' && c <= '9' && all (\d -> d >= '0' && d <= '9') rest

-- | The canonical @_listkey@: a whole number, or a string 'isCanonIndex'
-- accepts; 'Nothing' for any other key.
listKey :: Value -> Maybe Integer
listKey key = case key of
  VNum n | isIntegerF n -> Just (truncate n)
  Str s | isCanonIndex s -> Just (read s)
  _ -> Nothing

-- | True for a string or number key; a key of any other type misses a map.
isPropKey :: Value -> Bool
isPropKey key = case key of
  Str _ -> True
  VNum _ -> True
  _ -> False

-- | Count leading zero bits of a 32-bit word (JavaScript @Math.clz32@).
clz32 :: Int -> Int
clz32 n0 =
  let n = n0 .&. 0xFFFFFFFF
  in if n == 0 then 32 else go n 0
  where
    go n r = if (n .&. 0x80000000) /= 0 then r else go ((n `shiftL` 1) .&. 0xFFFFFFFF) (r + 1)

-- | Split a string on a delimiter character.
splitOn :: Char -> String -> [String]
splitOn c s = case break (== c) s of
  (a, []) -> [a]
  (a, _:rest) -> a : splitOn c rest

-- | True when the first string is a prefix of the second.
isPrefixOf' :: String -> String -> Bool
isPrefixOf' = isPrefixOf

-- | Replace every occurrence of a substring within a string.
replaceAll :: String -> String -> String -> String
replaceAll s find_ repl
  | null find_ = s
  | otherwise = go s
  where
    flen = length find_
    go [] = []
    go str@(c:rest) =
      if find_ `isPrefixOf` str then repl ++ go (drop flen str) else c : go rest

-- ---------------------------------------------------------------------------
-- Minor utilities
-- ---------------------------------------------------------------------------

-- | True when the value is a node (map or list).
isnode :: Value -> Bool
isnode (VMap _) = True
isnode (VList _) = True
isnode _ = False

-- | True when the value is a map node.
ismap :: Value -> Bool
ismap (VMap _) = True
ismap _ = False

-- | True when the value is a list node.
islist :: Value -> Bool
islist (VList _) = True
islist _ = False

-- | True when the value is a function ('VFunc').
isfunc :: Value -> Bool
isfunc (VFunc _) = True
isfunc _ = False

-- | True when the value can serve as a key (non-empty string or a number).
iskey :: Value -> Bool
iskey (Str s) = s /= ""
iskey (VNum _) = True
iskey _ = False

-- | True for empty\/absent values: noval, null, empty string, or an empty node.
isempty :: Value -> IO Bool
isempty v = case v of
  VNoval -> return True
  VNull -> return True
  Str s -> return (s == "")
  VList r -> null <$> readIORef r
  VMap m -> null <$> readIORef m
  _ -> return False

-- | Return the first value unless it is nullish, otherwise the default.
getdef :: Value -> Value -> Value
getdef v alt = if isNoval v then alt else v

-- | The canonical integer type tag of a value.
typify :: Value -> Int
typify v = case v of
  VNoval -> t_noval
  VNull -> t_scalar .|. t_null
  VBool _ -> t_scalar .|. t_boolean
  VNum n -> if isNaN n then t_noval
            else if isIntegerF n then t_scalar .|. t_number .|. t_integer
            else t_scalar .|. t_number .|. t_decimal
  Str _ -> t_scalar .|. t_string
  VFunc _ -> t_scalar .|. t_function
  VList _ -> t_node .|. t_list
  VMap _ -> t_node .|. t_map
  VSentinel _ -> t_node .|. t_map

-- | The canonical type name for a type-tag index.
typename :: Int -> String
typename t =
  let i = clz32 t
  in if i >= 0 && i < length typenameTbl then typenameTbl !! i else head typenameTbl

-- | Number of entries in a node (0 for non-nodes).
size :: Value -> IO Int
size v = case v of
  VList r -> length <$> readIORef r
  VMap m -> length <$> readIORef m
  Str s -> return (length s)
  VBool b -> return (if b then 1 else 0)
  VNum n -> return (floor n)
  _ -> return 0

-- | Coerce a value to its string-key form.
strkey :: Value -> String
strkey key = case key of
  VNoval -> s_mt
  Str s -> s
  VBool _ -> s_mt
  VNum n -> if isIntegerF n then numToString n else floorNumStr n
  _ -> s_mt

-- | Sorted map keys, or list indices as strings; @[]@ for non-nodes.
keysof :: Value -> IO [String]
keysof v = case v of
  VMap m -> sort . map fst <$> readMap m
  VList r -> do elems <- readIORef r; return [show i | i <- [0 .. length elems - 1]]
  _ -> return []

-- | Read a list element as JS reads an array: a 'listKey' from 0, so @01@,
-- @+1@, @-0@ and @-1@ miss ('VNoval' when out of range).
listIndex :: IORef [Value] -> Value -> IO Value
listIndex r key = do
  elems <- readIORef r
  return (case listKey key of
    Just i | 0 <= i && i < toInteger (length elems) -> elems !! fromInteger i
    _ -> VNoval)

-- | The stored value at a key, as the canonical @_readprop@: a list reads
-- 'listIndex', a map only a key 'isPropKey' accepts.
readprop :: Value -> Value -> IO Value
readprop v key = case v of
  VList r -> listIndex r key
  VMap m | isPropKey key -> do k <- jsString key; fromMaybe VNoval . lookup (T.pack k) <$> readIORef m
  _ -> return VNoval

-- | Read a node property by key, returning the alt value when absent.
getpropAlt :: Value -> Value -> Value -> IO Value
getpropAlt alt v key
  | isNoval v || isNoval key = return alt
  | otherwise = do
      out <- readprop v key
      return (if isNullish out then alt else out)

-- | Read a node property by key ('VNoval' when absent).
getprop :: Value -> Value -> IO Value
getprop = getpropAlt VNoval

-- | Internal raw property reader that preserves 'VNull' literally.
lookup_ :: Value -> Value -> IO Value
lookup_ v key
  | isNoval v || isNoval key = return VNoval
  | otherwise = readprop v key

-- | True when a node has a (non-nullish) value at the given key.
haskey :: Value -> Value -> IO Bool
haskey v key = (not . isNullish) <$> getprop v key

-- | Read a list element by key, returning the alt value when absent.
getelemAlt :: Value -> Value -> Value -> IO Value
getelemAlt alt v key
  | isNoval v || isNoval key = return alt
  | otherwise = do
      out <- case v of
        VList r ->
          -- A negative key counts from the end; any other reads as getprop does.
          case listKey key of
            Just nk | nk < 0 -> do
              len <- length <$> readIORef r
              listIndex r (VNum (fromInteger (toInteger len + nk)))
            Just _ -> listIndex r key
            Nothing -> return VNoval
        _ -> return VNoval
      if isNullish out
        then case alt of VFunc f -> f dummyInj VNoval "" VNoval; _ -> return alt
        else return out

-- | Read a list element by key ('VNoval' when absent).
getelem :: Value -> Value -> IO Value
getelem = getelemAlt VNoval

-- | Internal string-keyed property reader.
getpropRaw :: Value -> String -> IO Value
getpropRaw v k = case v of
  VMap m -> fromMaybe VNoval . lookup (T.pack k) <$> readIORef m
  VList r -> do
    elems <- readIORef r
    case readIntOpt k of
      Just i | i >= 0 && i < length elems -> return (elems !! i)
      _ -> return VNoval
  _ -> return VNoval

-- | Node entries as @(key, value)@ pairs — map entries or indexed list elements.
itemsPairs :: Value -> IO [(String, Value)]
itemsPairs v =
  if not (isnode v) then return []
  else do ks <- keysof v; mapM (\k -> (,) k <$> getpropRaw v k) ks

-- | Node entries as a list node of @[key, value]@ pairs.
items :: Value -> IO Value
items v = do
  ps <- itemsPairs v
  xs <- mapM (\(k, x) -> mkList [Str k, x]) ps
  mkList xs

-- | Map each node entry through a function, collecting the results into a list node.
itemsV :: Value -> ((String, Value) -> Value) -> IO Value
itemsV v f = do ps <- itemsPairs v; mkList (map f ps)

-- | Flatten nested lists up to the given depth.
flatten :: Int -> Value -> IO Value
flatten depth l =
  if not (islist l) then return l
  else do
    its <- listItems l
    out <- foldM go [] its
    mkList out
  where
    go acc item =
      if islist item && depth > 0
        then do f <- flatten (depth - 1) item; fis <- listItems f; return (acc ++ fis)
        else return (acc ++ [item])

-- | Keep the node entries satisfying the predicate (shadows 'Prelude.filter').
filter :: Value -> ((String, Value) -> Bool) -> IO Value
filter v check = do
  ps <- itemsPairs v
  mkList [x | (k, x) <- ps, check (k, x)]

-- | Set a node property, storing a null like any other value; returns the node.
setprop :: Value -> Value -> Value -> IO Value
setprop parent key v
  | not (iskey key) = return parent
  | otherwise = do
      condenseGuard parent
      case parent of
        VMap m -> do k <- jsString key; modifyIORef' m (opPut (T.pack k) v)
        VList r ->
          case listKey key of
            Nothing -> return ()
            Just ki -> do
              its <- readIORef r
              if ki >= 0
                then if ki >= toInteger (length its) then writeIORef r (its ++ [v])
                     else writeIORef r (setAt (fromInteger ki) v its)
                else writeIORef r (v : its)
        _ -> return ()
      return parent

-- | Delete a node property; returns the node.
delprop :: Value -> Value -> IO Value
delprop parent key
  | not (iskey key) = return parent
  | otherwise = do
      condenseGuard parent
      case parent of
        VMap m -> do k <- jsString key; modifyIORef' m (opDel (T.pack k))
        VList r ->
          case listKey key of
            Just ki | ki >= 0 -> do
              its <- readIORef r
              when (ki < toInteger (length its)) $ writeIORef r [x | (j, x) <- zip [0 ..] its, j /= ki]
            _ -> return ()
        _ -> return ()
      return parent

-- | Deep copy a value into fresh, independent nodes.
clone :: Value -> IO Value
clone v = case v of
  VList r -> do its <- readIORef r; xs <- mapM clone its; mkList xs
  VMap m -> do es <- readIORef m; es' <- mapM (\(k, x) -> (,) k <$> clone x) es; VMap <$> newIORef es'
  _ -> return v

-- | Sub-list\/substring by start\/end with an inclusive-end flag.
sliceM :: Value -> Value -> Value -> Bool -> IO Value
sliceM v start stop mutate = case v of
  VNum n -> do
    let low = case start of VNum s | n < s -> s; _ -> n
    return (VNum (case stop of VNum e | e - 1 < low -> e - 1; _ -> low))
  _ | islist v || isStr v -> do
        vlen <- size v
        let start' = case (start, stop) of (VNoval, x) | not (isNoval x) -> VNum 0; _ -> start
        case start' of
          VNum sf -> do
            let s0 = truncate sf :: Int
                (s1, e1) =
                  if s0 < 0 then (0, let e = vlen + s0 in if e < 0 then 0 else e)
                  else case stop of
                    VNum ef -> let e = truncate ef :: Int
                               in if e < 0 then (s0, let e2 = vlen + e in if e2 < 0 then 0 else e2)
                                  else if vlen < e then (s0, vlen) else (s0, e)
                    _ -> (s0, vlen)
                s2 = if vlen < s1 then vlen else s1
            if s2 > -1 && s2 <= e1 && e1 <= vlen
              then case v of
                VList r -> do its <- readIORef r
                              let sub = take (e1 - s2) (drop s2 its)
                              if mutate then writeIORef r sub >> return v else mkList sub
                Str str -> return (Str (take (e1 - s2) (drop s2 str)))
                _ -> return v
              else case v of
                VList r -> if mutate then writeIORef r [] >> return v else emptyList
                Str _ -> return (Str "")
                _ -> return v
          _ -> return v
  _ -> return v

-- | Sub-list\/substring over the half-open range @[start, end)@.
slice :: Value -> Value -> Value -> IO Value
slice v start stop = sliceM v start stop False

-- ----- regex helpers (uniform re_* API + in-tree Vregex) -----

-- | Coerce a value to the source text of a regular expression.
reStr :: Value -> IO String
reStr p = case p of Str s -> return s; _ -> jsString p

-- | Compile a pattern value into a regex value.
re_compile :: Value -> IO Value
re_compile p = case p of Str _ -> return p; _ -> Str <$> jsString p

-- | True when the regex matches the subject.
re_test :: Value -> Value -> IO Value
re_test p input = do ps <- reStr p; is <- reStr input; return (VBool (Vregex.testStr ps is))

-- | First match of the regex in the subject.
re_find :: Value -> Value -> IO Value
re_find p input = do
  ps <- reStr p
  is <- reStr input
  case Vregex.find (Vregex.compile ps) is of
    Just groups -> mkList (map Str groups)
    Nothing -> return VNull

-- | All matches of the regex in the subject, each as [whole, capture1, ...].
re_find_all :: Value -> Value -> IO Value
re_find_all p input = do
  ps <- reStr p
  is <- reStr input
  ms <- mapM (\m -> mkList (map Str m)) (Vregex.findAll (Vregex.compile ps) is)
  mkList ms

-- | Replace every regex match within the subject ($1..$9 and $& supported).
re_replace :: Value -> Value -> Value -> IO Value
re_replace p input r = do
  ps <- reStr p
  is <- reStr input
  rs <- reStr r
  return (Str (Vregex.replaceAll (Vregex.compile ps) is rs))

-- | Escape a value for literal use in a regex.
re_escape :: Value -> IO Value
re_escape = escre

-- | Escape a string for literal use in a regular expression.
escre :: Value -> IO Value
escre s = do
  str <- case s of Str x -> return x; VNoval -> return s_mt; _ -> jsString s
  return $ Str $ concatMap (\c -> if c `elem` ".*+?^${}()|[]\\" then ['\\', c] else [c]) str

-- | Percent-encode a string for use in a URL, by the bytes of its UTF-8.
escurl :: Value -> IO Value
escurl s = do
  str <- case s of Str x -> return x; VNoval -> return s_mt; _ -> jsString s
  return $ Str $ concatMap enc str
  where
    enc c = if unreserved c then [c] else concatMap (printf "%%%02X") (utf8 (fromEnum c))
    utf8 :: Int -> [Int]
    utf8 n
      | n < 0x80 = [n]
      | n < 0x800 = [0xC0 .|. shiftR n 6, low n]
      | n < 0x10000 = [0xE0 .|. shiftR n 12, low (shiftR n 6), low n]
      | otherwise = [0xF0 .|. shiftR n 18, low (shiftR n 12), low (shiftR n 6), low n]
    low n = 0x80 .|. (n .&. 0x3F)
    unreserved c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
                || (c >= '0' && c <= '9') || c `elem` "-_.!~*'()"

-- ----- json_encode / stringify / jsonify / pad / join / pathify -----

-- | Format an 'Int' as a zero-padded four-digit hex string.
pad4hex :: Int -> String
pad4hex n = let h = showHex n "" in replicate (4 - length h) '0' ++ h

-- | Core JSON encoder (sort-keys and optional indent) shared by 'stringify' \/ 'jsonify'.
jsonEncode :: Bool -> Maybe Int -> Value -> IO String
jsonEncode = jsonEncodeWith Nothing

-- | 'jsonEncode', printing a function value as the given string rather than @null@.
jsonEncodeWith :: Maybe String -> Bool -> Maybe Int -> Value -> IO String
jsonEncodeWith func srt indent = \v -> do s <- enc v 0; return (s "")
  where
    -- Build with ShowS (difference lists): composition is O(1) and the string
    -- is rendered once at the end, so a deep tree is not re-copied once per
    -- ancestor level the way `++` / intercalate on [Char] did (O(n*depth)).
    escS s = showChar '"' . foldr (\c acc -> esccS c . acc) id s . showChar '"'
    esccS c = case c of
      '"' -> showString "\\\""
      '\\' -> showString "\\\\"
      '\n' -> showString "\\n"
      '\r' -> showString "\\r"
      '\t' -> showString "\\t"
      _ | fromEnum c < 32 -> showString ("\\u" ++ pad4hex (fromEnum c))
        | otherwise -> showChar c
    interS _ [] = id
    interS _ [x] = x
    interS sep (x : xs) = x . sep . interS sep xs
    enc :: Value -> Int -> IO ShowS
    enc val level = case val of
      VNoval -> return (showString "null")
      VNull -> return (showString "null")
      VBool b -> return (showString (if b then "true" else "false"))
      VNum n -> return (showString (if isNaN n || isInfinite n then "null" else numToString n))
      Str s -> return (escS s)
      VFunc _ -> return (maybe (showString "null") escS func)
      VSentinel _ -> return (showString "null")
      VList r -> do
        its <- readIORef r
        if null its then return (showString "[]") else case indent of
          Just ind -> do
            let padStr = showString (replicate (ind * (level + 1)) ' ')
                cpad = showString (replicate (ind * level) ' ')
            parts <- mapM (\x -> (padStr .) <$> enc x (level + 1)) its
            return (showString "[\n" . interS (showString ",\n") parts . showChar '\n' . cpad . showChar ']')
          Nothing -> do
            parts <- mapM (\x -> enc x (level + 1)) its
            return (showChar '[' . interS (showChar ',') parts . showChar ']')
      VMap m -> do
        es <- readMap m
        let ks0 = map fst es
            ks = if srt then sort ks0 else ks0
        if null ks then return (showString "{}") else case indent of
          Just ind -> do
            let padStr = showString (replicate (ind * (level + 1)) ' ')
                cpad = showString (replicate (ind * level) ' ')
            parts <- mapM (\k -> do x <- maybe (return VNoval) return (lookup k es)
                                    xs <- enc x (level + 1)
                                    return (padStr . escS k . showString ": " . xs)) ks
            return (showString "{\n" . interS (showString ",\n") parts . showChar '\n' . cpad . showChar '}')
          Nothing -> do
            parts <- mapM (\k -> do x <- maybe (return VNoval) return (lookup k es)
                                    xs <- enc x (level + 1)
                                    return (escS k . showChar ':' . xs)) ks
            return (showChar '{' . interS (showChar ',') parts . showChar '}')

-- | True when the value graph contains a reference cycle.
hasCycle :: Value -> IO Bool
hasCycle v0 = do
  seen <- newIORef []
  let sameNode (VList a) (VList b) = a == b
      sameNode (VMap a) (VMap b) = a == b
      sameNode _ _ = False
      -- Track only the current recursion PATH (push on entry, pop on exit), so
      -- the `any (sameNode …)` scan runs over a depth-sized list — O(n*depth)
      -- rather than O(n^2). A node on its own ancestor path is a real cycle.
      go v = case v of
        VList r -> do
          s <- readIORef seen
          if any (sameNode v) s then return True
          else do
            modifyIORef' seen (v :)
            xs <- readIORef r
            res <- anyM go xs
            modifyIORef' seen tail
            return res
        VMap m -> do
          s <- readIORef seen
          if any (sameNode v) s then return True
          else do
            modifyIORef' seen (v :)
            es <- readIORef m
            res <- anyM (go . snd) es
            modifyIORef' seen tail
            return res
        _ -> return False
  go v0

-- | Wrap a string in an ANSI 256-colour escape for pretty output.
prettyColor :: String -> String
prettyColor valstr =
  let colors = [81, 118, 213, 39, 208, 201, 45, 190, 129, 51, 160, 121, 226, 33, 207, 69]
      c = map (\n -> "\ESC[38;5;" ++ show (n :: Int) ++ "m") colors
      clen = length c
      r = "\ESC[0m"
      step (d, o, t) ch
        | ch == '{' || ch == '[' = let d2 = d + 1; o2 = c !! (d2 `mod` clen) in (d2, o2, t ++ o2 ++ [ch])
        | ch == '}' || ch == ']' = let t2 = t ++ o ++ [ch]; d2 = d - 1; o2 = c !! (((d2 `mod` clen) + clen) `mod` clen) in (d2, o2, t2)
        | otherwise = (d, o, t ++ o ++ [ch])
      (_, _, res) = foldl step (0 :: Int, head c, head c) valstr
  in res ++ r

-- | Compact JSON-ish rendering with sort and max-length options.
stringifyFull :: Value -> Value -> Bool -> IO String
stringifyFull v maxlen pretty = case v of
  VNoval -> return (if pretty then "<>" else s_mt)
  _ -> do
    valstr <- case v of
      Str s -> return s
      _ -> do
        cyc <- hasCycle v
        if cyc then return "__STRINGIFY_FAILED__"
        else do s <- jsonEncodeWith (Just s_funcviz) True Nothing v; return (L.filter (/= '"') s)
    let valstr2 = case maxlen of
          VNum m | m > -1 -> let mi = truncate m; l = length valstr
                             in if mi < l then take (max 0 (mi - 3)) valstr ++ "..." else valstr
          _ -> valstr
    if pretty then return (prettyColor valstr2) else return valstr2

-- | Compact, human-readable JSON-ish rendering of a value.
stringify :: Value -> IO String
stringify v = stringifyFull v VNoval False

-- | 'stringify' truncated to a maximum length.
stringifyMax :: Value -> Value -> IO String
stringifyMax v maxlen = stringifyFull v maxlen False

-- | Pretty, indented JSON rendering of a value.
jsonify :: Value -> Value -> IO String
jsonify v flags = case v of
  VNoval -> return s_null
  _ -> do
    indentV <- getpropAlt (VNum 2) flags (Str "indent")
    let indent = case indentV of VNum n -> truncate n; _ -> 2
    str <- if indent > 0 then jsonEncode False (Just indent) v else jsonEncode False Nothing v
    offV <- getpropAlt (VNum 0) flags (Str "offset")
    let off = case offV of VNum n -> truncate n; _ -> 0
    if off > 0
      then case lines str of
        (_:rest) -> return ("{\n" ++ intercalate "\n" (map (\l -> replicate off ' ' ++ l) rest))
        [] -> return str
      else return str

-- | Pad a value's string form to a width with a fill character.
pad :: Value -> Value -> Value -> IO String
pad s padding padchar = do
  str <- case s of Str x -> return x; VNull -> return "null"; _ -> stringify s
  let p = case padding of VNum n -> truncate n; _ -> 44
      pc = case padchar of Str x -> take 1 (x ++ " "); _ -> " "
  return $ if p > -1
    then let n = p - length str in if n > 0 then str ++ concat (replicate n pc) else str
    else let n = (-p) - length str in if n > 0 then concat (replicate n pc) ++ str else str

-- | Join a list's elements into a string with a separator.
join :: Value -> Value -> Bool -> IO String
join arr sep url =
  if not (islist arr) then return s_mt
  else do
    sepdef <- case sep of VNoval -> return ","; VNull -> return ","; Str s -> return s; _ -> jsString sep
    let single = length sepdef == 1
        sc = if single then head sepdef else ' '
        stripTrailing = reverse . dropWhile (== sc) . reverse
        stripLeading = dropWhile (== sc)
        collapse str = build 0 str
          where
            nn = length str
            build i s = case s of
              [] -> []
              (ch:_) | ch == sc ->
                let run = takeWhile (== sc) s
                    j = i + length run
                    rest = drop (length run) s
                in if i > 0 && j < nn then sc : build j rest else run ++ build j rest
              _ -> let (seg, rest) = break (== sc) s in seg ++ build (i + length seg) rest
    its <- listItems arr
    let sarr = length its
        process idx s =
          let s1 = if single
                     then if url && idx == 0 then stripTrailing s
                          else let a = if idx > 0 then stripLeading s else s
                                   b = if idx < sarr - 1 || not url then stripTrailing a else a
                               in collapse b
                     else s
          in if s1 /= s_mt then [s1] else []
        out = concat [process idx s | (idx, s) <- zip [0 ..] [s | Str s <- its, s /= s_mt]]
    return (intercalate sepdef out)

-- | Join path parts into a normalised URL.
joinurl :: Value -> IO String
joinurl arr = join arr (Str "/") True

-- | Substring\/regex replacement over a value's string form.
replace :: Value -> Value -> Value -> IO String
replace s from_ to_ = do
  let ts = typify s
  rs <- if (t_string .&. ts) == 0 then stringify s
        else if ((t_noval .|. t_null) .&. ts) > 0 then return s_mt
        else stringify s
  to_s <- case to_ of Str x -> return x; _ -> jsString to_
  case from_ of
    Str f | f /= "" -> return (replaceAll rs f to_s)
    _ -> return rs

-- | Render a path value as a dotted string, with an absent-path marker option.
pathifyFull :: Value -> Value -> Value -> Bool -> IO String
pathifyFull v startin endin absent = do
  mpath <- if islist v then Just <$> listItems v
           else return (if iskey v then Just [v] else Nothing)
  let start = case startin of VNum n -> if n > -1 then truncate n else 0; _ -> 0
      endn = case endin of VNum n -> if n > -1 then truncate n else 0; _ -> 0
  pstr <- case mpath of
    Just p | start >= 0 -> do
      let len = length p
          e = max 0 (len - endn)
          s = min start len
          sub = if s <= e then take (e - s) (drop s p) else []
      if null sub then return (Just "<root>")
      else do
        let fp = L.filter iskey sub
            mapped = map (\pp -> case pp of
                       VNum n -> floorNumStr n
                       Str x -> L.filter (/= '.') x
                       _ -> "") fp
        return (Just (intercalate "." mapped))
    _ -> return Nothing
  case pstr of
    Just s -> return s
    Nothing -> do
      tl <- if absent then return s_mt else do st <- stringifyMax v (VNum 47); return (s_cn ++ st)
      return ("<unknown-path" ++ tl ++ ">")

-- | Render a path value as a human-readable dotted string.
pathify :: Value -> IO String
pathify v = pathifyFull v VNoval VNoval False

-- ---------------------------------------------------------------------------
-- walk / merge
-- ---------------------------------------------------------------------------

-- | A 'walk' callback: key, value, parent and path to a replacement value.
type WalkFn = Value -> Value -> Value -> Value -> IO Value

-- | Depth-first walk applying optional before\/after transforms at each node.
walk :: Maybe WalkFn -> Maybe WalkFn -> Value -> Value -> IO Value
walk before after md v = walkImpl before after md VNoval VNoval Nothing v

-- | Recursive worker behind 'walk' (carries parent, path and depth).
walkImpl :: Maybe WalkFn -> Maybe WalkFn -> Value -> Value -> Value -> Maybe Value -> Value -> IO Value
walkImpl before after md key parent mpath v = do
  path <- maybe emptyList return mpath
  depth <- size path
  out0 <- case before of Nothing -> return v; Just f -> f key v parent path
  let mdv = case md of VNum n -> if n >= 0 then truncate n else maxdepth; _ -> maxdepth
  if mdv == 0 || (mdv > 0 && mdv <= depth)
    then return out0
    else do
      when (isnode out0) $ do
        prefix <- listItems path
        ps <- itemsPairs out0
        forM_ ps $ \(ckey, child) -> do
          childpath <- mkList (prefix ++ [Str ckey])
          result <- walkImpl before after (VNum (fromIntegral mdv)) (Str ckey) out0 (Just childpath) child
          case out0 of
            VMap m -> modifyIORef' m (opPut (T.pack ckey) result)
            VList r -> modifyIORef' r (\xs -> [if i == (read ckey :: Int) then result else x | (i, x) <- zip [0 :: Int ..] xs])
            _ -> return ()
      case after of Nothing -> return out0; Just f -> f key out0 parent path

-- | Deep-merge the source node into the destination in place.
mergeD :: Value -> Value -> IO Value
mergeD objs maxd = do
  let md = case maxd of VNum n -> if n < 0 then 0 else truncate n; _ -> 32
  if not (islist objs) then return objs
  else do
    l <- listItems objs
    let lenlist = length l
    if lenlist == 0 then return VNoval
    else if lenlist == 1 then return (head l)
    else do
      out0 <- do em <- emptyMap; getpropAlt em objs (VNum 0)
      outRef <- newIORef out0
      forM_ [1 .. lenlist - 1] $ \oi -> do
        let obj = l !! oi
        if not (isnode obj) then writeIORef outRef obj
        else do
          o <- readIORef outRef
          cur <- newIORef [o]
          dst <- newIORef [o]
          let grow ref nn = do a <- readIORef ref; when (length a <= nn) (writeIORef ref (a ++ replicate (nn + 1 - length a) VNoval))
              before key vv _parent path = do
                pii <- size path
                if md <= pii then do
                  grow cur pii
                  modifyIORef' cur (setAt pii vv)
                  when (pii > 0) $ do c <- readIORef cur; _ <- setprop (c !! (pii - 1)) key vv; return ()
                  return VNoval
                else if not (isnode vv) then do
                  grow cur pii; modifyIORef' cur (setAt pii vv); return vv
                else do
                  grow dst pii; grow cur pii
                  dpi <- if pii > 0 then do d <- readIORef dst; getprop (d !! (pii - 1)) key
                                    else do d <- readIORef dst; return (d !! pii)
                  modifyIORef' dst (setAt pii dpi)
                  let tval = dpi
                  if (islist vv && islist tval) || (ismap vv && ismap tval) then do
                    modifyIORef' cur (setAt pii tval); return vv
                  else do
                    -- Otherwise the override wins: it is copied, taking nothing
                    -- from the destination, so no later merge writes into it.
                    nn <- if islist vv then emptyList else emptyMap
                    modifyIORef' cur (setAt pii nn)
                    modifyIORef' dst (setAt pii VNoval)
                    return vv
              after key vv parent path = do
                ci <- size path
                if ci < 1 then do c <- readIORef cur; return (if not (null c) then head c else vv)
                else do
                  c <- readIORef cur
                  let target = if ci - 1 < length c then c !! (ci - 1) else VNoval
                      value = if ci < length c then c !! ci else VNoval
                  _ <- setprop target key value
                  -- walk writes this back into the override, so it is the
                  -- override's own child, leaving the override unchanged.
                  lookup_ parent key
          res <- walk (Just before) (Just after) VNoval obj
          writeIORef outRef res
      when (md == 0) $ do
        o <- getprop objs (VNum (fromIntegral (lenlist - 1)))
        nn <- if islist o then emptyList else if ismap o then emptyMap else return o
        writeIORef outRef nn
      readIORef outRef

-- | Deep-merge a list of nodes left-to-right (later values win); returns the merged node.
merge :: Value -> IO Value
merge objs = mergeD objs VNoval

-- ---------------------------------------------------------------------------
-- getpath / setpath
-- ---------------------------------------------------------------------------

-- | Accessors reading the @base@\/@dparent@\/@meta@\/@key@\/@dpath@ fields out of an 'InjArg'.
iaBase, iaDparent, iaMeta, iaKey, iaDpath :: InjArg -> IO Value
iaBase ia = case ia of IInj i -> readIORef (iBase i); IDef d -> return (dBase d); INone -> return VNoval
iaDparent ia = case ia of IInj i -> readIORef (iDparent i); IDef d -> return (dDparent d); INone -> return VNoval
iaMeta ia = case ia of IInj i -> readIORef (iMeta i); IDef d -> return (dMeta d); INone -> return VNoval
iaKey ia = case ia of IInj i -> readIORef (iKey i); IDef d -> return (dKey d); INone -> return VNoval
iaDpath ia = case ia of IInj i -> readIORef (iDpath i); IDef d -> return (dDpath d); INone -> return VNoval

-- | The custom injector handler carried by an 'InjArg', if any.
iaHandler :: InjArg -> IO (Maybe Injector)
iaHandler ia = case ia of IInj i -> Just <$> readIORef (iHandler i); IDef d -> return (dHandler d); INone -> return Nothing

-- | True unless the 'InjArg' is 'INone'.
iaIsSome :: InjArg -> Bool
iaIsSome INone = False
iaIsSome _ = True

-- | Split a @meta$...@ style string into its @(prefix, name, suffix)@ parts.
metaPathMatch :: String -> Maybe (String, String, String)
metaPathMatch s = case break (== '$') s of
  (pre, '$':rest) | not (null pre) ->
     case rest of
       (op:after) | (op == '=' || op == '~') && not (null after) -> Just (pre, [op], after)
       _ -> Nothing
  _ -> Nothing

-- | Resolve a dotted\/list path against a store; the by-example @\`$...\`@ path reader.
getpath :: InjArg -> Value -> Value -> IO Value
getpath inj store0 path = do
  mpa <- case path of
    VList r -> mapM listPart <$> readIORef r
    Str s -> return (Just (map Str (splitOn '.' s)))
    VNum n -> return (Just [Str (numToString n)])
    _ -> return Nothing
  base <- iaBase inj
  condensed <- iscondensed store0
  case mpa of
    Nothing -> return VNoval
    -- A condensed store answers as the node it was built from, touching only
    -- the nodes on the path. base would change what the walk resolves
    -- against, so with one the store is expanded instead.
    Just pa0 | condensed && isNullish base -> do
      parts <- mkList pa0
      root <- condenseRoot store0
      found <- condenseResolve store0 root parts
      v <- if found < 0 then return VNoval else condenseMaterialise store0 found
      -- Group A: an ordinary getpath reads a stored null as absent.
      return (if isNullish v then VNoval else v)
    Just pa0 -> do
      store <- if condensed then expand store0 else return store0
      dparent <- iaDparent inj
      injMeta <- iaMeta inj
      injKey <- iaKey inj
      dpath <- iaDpath inj
      src <- if iskey base then getpropAlt store store base else return store
      let numparts = length pa0
      paRef <- newIORef pa0
      vRef <- newIORef store
      let arrGet i = do pa <- readIORef paRef; return (if i >= 0 && i < length pa then pa !! i else VNoval)
      p0init <- arrGet 0
      if isNoval path || isNoval store || (numparts == 1 && vStrEq p0init s_mt) || numparts == 0
        then writeIORef vRef src
        else do
          when (numparts == 1) $ do p0 <- arrGet 0; gv <- getprop store p0; writeIORef vRef gv
          vcur <- readIORef vRef
          if isfunc vcur then return ()
          else do
            writeIORef vRef src
            p0 <- arrGet 0
            case p0 of
              Str s0 -> case metaPathMatch s0 of
                Just (g1, _, g3) | not (isNoval injMeta) && iaIsSome inj -> do
                  mv <- getprop injMeta (Str g1); writeIORef vRef mv
                  modifyIORef' paRef (setAt 0 (Str g3))
                _ -> return ()
              _ -> return ()
            let countAsc p acc = do nxt <- arrGet (p + 1); if vStrEq nxt s_mt then countAsc (p + 1) (acc + 1) else return (acc, p)
                loop pii = do
                  vc <- readIORef vRef
                  if isNoval vc || pii >= numparts then return ()
                  else do
                    raw <- arrGet pii
                    part0 <- case raw of
                      Str s | iaIsSome inj && s == s_dkey -> return (if not (isNoval injKey) then injKey else raw)
                      Str s | "$GET:" `isPrefixOf` s -> do sl <- sliceM (Str s) (VNum 5) (VNum (-1)) False; gp <- getpath INone src sl; Str <$> stringify gp
                      Str s | "$REF:" `isPrefixOf` s -> do sl <- sliceM (Str s) (VNum 5) (VNum (-1)) False; sp <- getprop store (Str s_dspec); gp <- getpath INone sp sl; Str <$> stringify gp
                      Str s | iaIsSome inj && "$META:" `isPrefixOf` s -> do sl <- sliceM (Str s) (VNum 6) (VNum (-1)) False; gp <- getpath INone injMeta sl; Str <$> stringify gp
                      _ -> return raw
                    -- $$ escapes $; skip replaceAll (which rebuilds the whole
                    -- string) for the common segment that has no "$$".
                    let part = case part0 of
                          Str s -> Str (if "$$" `isInfixOf` s then replaceAll s "$$" "$" else s)
                          _ -> Str (strkey part0)
                    if vStrEq part s_mt then do
                      (ascends0, pii2) <- countAsc pii 0
                      if iaIsSome inj && ascends0 > 0 then do
                        let ascends = if pii2 == numparts - 1 then ascends0 - 1 else ascends0
                        if ascends == 0 then do writeIORef vRef dparent; loop (pii2 + 1)
                        else do
                          pa2 <- readIORef paRef
                          let tailparts = drop (pii2 + 1) pa2
                          sl <- sliceM dpath (VNum (fromIntegral (negate ascends))) VNoval False
                          tl <- mkList tailparts
                          inner <- mkList [sl, tl]
                          fullpath <- flatten 1 inner
                          dsz <- size dpath
                          if ascends <= dsz then do gp <- getpath INone store fullpath; writeIORef vRef gp
                          else writeIORef vRef VNoval
                      else do writeIORef vRef dparent; loop (pii2 + 1)
                    else do
                      gp <- getprop vc part; writeIORef vRef gp; loop (pii + 1)
            loop 0
      mh <- iaHandler inj
      case mh of
        Just h | iaIsSome inj -> do
          refp <- pathify path
          vc <- readIORef vRef
          case inj of
            IInj i -> do r <- h i vc refp store; writeIORef vRef r
            _ -> do r <- h dummyInj vc refp store; writeIORef vRef r
        _ -> return ()
      readIORef vRef
  where
    -- A number part reads as String(n); any other part misses the path.
    listPart p = case p of
      VNum n -> Just (Str (numToString n))
      Str _ -> Just p
      _ -> Nothing

-- | Set the value at a path within a node, creating intermediate nodes as needed.
setpath :: Value -> Value -> Value -> IO Value
setpath store path v = do
  condenseGuard store
  let ptype = typify path
  parts <- if (t_list .&. ptype) > 0 then (listItems path >>= mkList)
           else if (t_string .&. ptype) > 0 then (case path of Str s -> mkList (map Str (splitOn '.' s)); _ -> emptyList)
           else if (t_number .&. ptype) > 0 then mkList [path]
           else return VNoval
  if isNoval parts then return VNoval
  else do
    numparts <- size parts
    parentRef <- newIORef store
    forM_ [0 .. numparts - 2] $ \pii -> do
      parent <- readIORef parentRef
      pkey <- getelem parts (VNum (fromIntegral pii))
      np0 <- getprop parent pkey
      np <- if not (isnode np0) then do
              nextpart <- getelem parts (VNum (fromIntegral (pii + 1)))
              nn <- if (t_number .&. typify nextpart) > 0 then emptyList else emptyMap
              _ <- setprop parent pkey nn; return nn
            else return np0
      writeIORef parentRef np
    parent <- readIORef parentRef
    lastkey <- getelem parts (VNum (-1))
    if is_delete v then delprop parent lastkey >> return parent
    else setprop parent lastkey v >> return parent

-- ---------------------------------------------------------------------------
-- string-pattern helpers (RE2-subset-free)
-- ---------------------------------------------------------------------------

-- | Recognise a whole-string @\`...\`@ injection and return its inner expression.
injectionFull :: String -> Maybe String
injectionFull s =
  let n = length s
  in if n >= 2 && head s == '`' && last s == '`'
     then let inner = take (n - 2) (drop 1 s)
          in if '`' `elem` inner then Nothing
             else if isDollarUpper inner then Just (takeDollarName inner) else Just inner
     else Nothing
  where
    upper c = c >= 'A' && c <= 'Z'
    digit c = c >= '0' && c <= '9'
    lengthLetters str j = if j < length str && upper (str !! j) then lengthLetters str (j + 1) else j
    lettersDigits str k = if k < length str && digit (str !! k) then lettersDigits str (k + 1) else k
    isDollarUpper inner =
      length inner > 1 && head inner == '$' &&
      let le = lengthLetters inner 1
      in le > 1 && lettersDigits inner le == length inner
    takeDollarName inner = take (lengthLetters inner 1) inner

-- | Replace each @\`...\`@ backtick injection inside a string via the given expander.
injectionPartialReplace :: String -> (String -> IO String) -> IO String
injectionPartialReplace s f = go s
  where
    go [] = return []
    go ('`':rest) = case break (== '`') rest of
      (inner, '`':rest2) -> do r <- f inner; rs <- go rest2; return (r ++ rs)
      -- no closing backtick: break's second element is empty here, so emit the
      -- literal '`' and carry on. A catch-all (not `(_, [])`) keeps GHC's
      -- exhaustiveness checker happy since it can't prove the suffix is empty.
      _ -> do rs <- go rest; return ('`' : rs)
    go (c:rest) = (c :) <$> go rest

-- | Rewrite @$NAME@ transform directives to their canonical spellings.
replaceTransformNames :: String -> String
replaceTransformNames = go
  where
    upper c = c >= 'A' && c <= 'Z'
    go [] = []
    go ('`':'$':rest) =
      let (letters, rest2) = span upper rest
      in case rest2 of
           ('`':rest3) | not (null letters) -> map toLower letters ++ go rest3
           _ -> '`' : go ('$':rest)
    go (c:rest) = c : go rest

-- ---------------------------------------------------------------------------
-- Injection state
-- ---------------------------------------------------------------------------

-- | Create a fresh injection state ('Inj') for a value and store.
newInj :: Value -> Value -> IO Inj
newInj v parent = do
  keys <- mkList [Str s_dtop]
  path <- mkList [Str s_dtop]
  nodes <- mkList [parent]
  errs <- emptyList
  meta <- emptyMap
  dpath <- mkList [Str s_dtop]
  Inj <$> newIORef m_val <*> newIORef False <*> newIORef 0
      <*> newIORef keys <*> newIORef (Str s_dtop) <*> newIORef v
      <*> newIORef parent <*> newIORef path <*> newIORef nodes
      <*> newIORef injectHandler <*> newIORef errs <*> newIORef meta
      <*> newIORef VNoval <*> newIORef dpath <*> newIORef (Str s_dtop)
      <*> newIORef Nothing <*> newIORef Nothing <*> newIORef VNoval
      <*> newIORef False

-- | Recurse the injection engine into a node's children.
injDescend :: Inj -> IO Value
injDescend inj = do
  meta <- readIORef (iMeta inj)
  case meta of
    VMap _ -> do
      d <- getpropRaw meta "__d"
      let dn = case d of VNum n -> n; _ -> 0
      _ <- setprop meta (Str "__d") (VNum (dn + 1)); return ()
    _ -> return ()
  path <- readIORef (iPath inj)
  parentkey <- getelem path (VNum (-2))
  dparent <- readIORef (iDparent inj)
  if isNoval dparent then do
    dpath <- readIORef (iDpath inj)
    sz <- size dpath
    when (sz > 1) $ do its <- listItems dpath; nl <- mkList (its ++ [parentkey]); writeIORef (iDpath inj) nl
  else when (not (isNoval parentkey)) $ do
    dp <- getprop dparent parentkey; writeIORef (iDparent inj) dp
    dpath <- readIORef (iDpath inj)
    lastpart <- getelem dpath (VNum (-1))
    pk <- jsString parentkey
    if vStrEq lastpart ("$:" ++ pk)
      then do sl <- sliceM dpath (VNum (-1)) VNoval False; writeIORef (iDpath inj) sl
      else do its <- listItems dpath; nl <- mkList (its ++ [parentkey]); writeIORef (iDpath inj) nl
  readIORef (iDparent inj)

-- | Derive the child injection state for one entry of a node.
injChild :: Inj -> Int -> Value -> IO Inj
injChild inj keyi keys = do
  kv <- getelem keys (VNum (fromIntegral keyi))
  let key = strkey kv
  v <- readIORef (iIval inj)
  ival <- getprop v (Str key)
  ipath <- readIORef (iPath inj); pitems <- listItems ipath; npath <- mkList (pitems ++ [Str key])
  inodes <- readIORef (iNodes inj); nitems <- listItems inodes; nnodes <- mkList (nitems ++ [v])
  idpath <- readIORef (iDpath inj); ditems <- listItems idpath; ndpath <- mkList ditems
  mode <- readIORef (iMode inj); full <- readIORef (iFull inj); handler <- readIORef (iHandler inj)
  errs <- readIORef (iErrs inj); meta <- readIORef (iMeta inj); base <- readIORef (iBase inj)
  modify <- readIORef (iModify inj); dparent <- readIORef (iDparent inj); extra <- readIORef (iExtra inj)
  Inj <$> newIORef mode <*> newIORef full <*> newIORef keyi
      <*> newIORef keys <*> newIORef (Str key) <*> newIORef ival
      <*> newIORef v <*> newIORef npath <*> newIORef nnodes
      <*> newIORef handler <*> newIORef errs <*> newIORef meta
      <*> newIORef dparent <*> newIORef ndpath <*> newIORef base
      <*> newIORef modify <*> newIORef (Just inj) <*> newIORef extra
      <*> newIORef False

-- | Write a value into an ancestor of the current injection target.
injSetval :: Int -> Inj -> Value -> IO Value
injSetval ancestor inj v = do
  (target, key) <- if ancestor < 2
    then do p <- readIORef (iParent inj); k <- readIORef (iKey inj); return (p, k)
    else do ns <- readIORef (iNodes inj); ps <- readIORef (iPath inj)
            t <- getelem ns (VNum (fromIntegral (negate ancestor)))
            k <- getelem ps (VNum (fromIntegral (negate ancestor)))
            return (t, k)
  -- A list keeps the removed slot as a hole until inject's loop ends.
  if isNoval v then (if ancestor < 2 && islist target then setprop target key skip else delprop target key)
  else setprop target key v

-- | Write a value into the immediate parent of the injection target.
injSetval1 :: Inj -> Value -> IO Value
injSetval1 = injSetval 1

-- | Placeholder 'Inj' for the two corpus-unreached paths that need one (built with 'unsafePerformIO'; do not rely on its state).
dummyInj :: Inj
dummyInj = unsafePerformIO $ do
  parent <- mkMap [(s_dtop, VNoval)]
  newInj VNoval parent
{-# NOINLINE dummyInj #-}

-- ---------------------------------------------------------------------------
-- inject
-- ---------------------------------------------------------------------------

-- | Run the injection engine: expand @\`...\`@ references in a spec against a store.
inject :: InjArg -> Value -> Value -> IO Value
inject injarg v store = do
  state <- case injarg of
    IInj i -> return i
    _ -> do
      parent <- mkMap [(s_dtop, v)]
      i <- newInj v parent
      writeIORef (iDparent i) store
      el <- emptyList
      errs <- getpropAlt el store (Str s_derrs)
      writeIORef (iErrs i) errs
      meta <- readIORef (iMeta i)
      case meta of VMap _ -> setprop meta (Str "__d") (VNum 0) >> return (); _ -> return ()
      case injarg of
        IDef d -> do
          case dModify d of Just _ -> writeIORef (iModify i) (dModify d); Nothing -> return ()
          when (not (isNoval (dExtra d))) $ writeIORef (iExtra i) (dExtra d)
          when (not (isNoval (dMeta d))) $ writeIORef (iMeta i) (dMeta d)
          case dHandler d of Just h -> writeIORef (iHandler i) h; Nothing -> return ()
        _ -> return ()
      return i
  _ <- injDescend state
  writeIORef (iNamed state) False
  v' <- if isnode v then do
          nodekeys0 <- case v of
            VMap m -> do es <- readMap m
                         let ks = map fst es
                             normal = sort (L.filter (not . isInfixOf "`$") ks)
                             trans = sort (L.filter (isInfixOf "`$") ks)
                         writeIORef (iNamed state) (not (null normal))
                         return (normal ++ trans)
            VList r -> do its <- readIORef r; return [show i | i <- [0 .. length its - 1]]
            _ -> return []
          nkRef <- newIORef nodekeys0
          nkiRef <- newIORef 0
          let loop = do
                nki <- readIORef nkiRef
                nks <- readIORef nkRef
                if nki >= length nks then return ()
                else do
                  keysv <- mkList (map Str nks)
                  childinj <- injChild state nki keysv
                  nodekeyV <- readIORef (iKey childinj)
                  writeIORef (iMode childinj) m_keypre
                  nkstr <- jsString nodekeyV
                  prekey <- injectstr nkstr store (Just childinj)
                  ck <- readIORef (iKeys childinj); ckl <- listItems ck; ckls <- mapM jsString ckl
                  writeIORef nkRef ckls
                  when (not (isNoval prekey)) $ do
                    iv <- getprop v prekey
                    writeIORef (iIval childinj) iv
                    writeIORef (iMode childinj) m_val
                    _ <- inject (IInj childinj) iv store
                    ck2 <- readIORef (iKeys childinj); ckl2 <- listItems ck2; ckls2 <- mapM jsString ckl2
                    writeIORef nkRef ckls2
                    writeIORef (iMode childinj) m_keypost
                    _ <- injectstr nkstr store (Just childinj)
                    ck3 <- readIORef (iKeys childinj); ckl3 <- listItems ck3; ckls3 <- mapM jsString ckl3
                    writeIORef nkRef ckls3
                  cki <- readIORef (iKeyi childinj)
                  writeIORef nkiRef (cki + 1)
                  loop
          loop
          case v of VList r -> modifyIORef' r (L.filter (not . is_skip)); _ -> return ()
          return v
        else case v of
          Str _ -> do
            writeIORef (iMode state) m_val
            sv <- jsString v
            nv <- injectstr sv store (Just state)
            when (not (is_skip nv)) $ injSetval1 state nv >> return ()
            return nv
          _ -> return v
  modify <- readIORef (iModify state)
  case modify of
    Just f | not (is_skip v') -> do
      mkey <- readIORef (iKey state); mparent <- readIORef (iParent state); mval <- getprop mparent mkey
      f (if is_skip mval then VNoval else mval) mkey mparent state
    _ -> return ()
  writeIORef (iIval state) v'
  parentS <- readIORef (iParent state)
  lookup_ parentS (Str s_dtop)

-- | Default injector handler dispatching @$@ directives during injection.
injectHandler :: Injector
injectHandler inj v refstr store = do
  let iscmd = isfunc v && (refstr == "" || s_ds `isPrefixOf` refstr)
  if iscmd then case v of VFunc f -> f inj v refstr store; _ -> return v
  else do
    mode <- readIORef (iMode inj); full <- readIORef (iFull inj)
    if mode == m_val && full then do _ <- injSetval1 inj v; return v else return v

-- | Expand the injections within a single string.
injectstr :: String -> Value -> Maybe Inj -> IO Value
injectstr v store injOpt =
  if v == s_mt then return (Str s_mt)
  else case injectionFull v of
    Just pathref0 -> do
      case injOpt of Just i -> writeIORef (iFull i) True; Nothing -> return ()
      let pathref = if length pathref0 > 3 then replaceAll (replaceAll pathref0 "$BT" s_bt) "$DS" s_ds else pathref0
          ia = case injOpt of Just i -> IInj i; Nothing -> INone
      getpath ia store (Str pathref)
    Nothing -> do
      out <- injectionPartialReplace v $ \ref0 -> do
        let refp = if length ref0 > 3 then replaceAll (replaceAll ref0 "$BT" s_bt) "$DS" s_ds else ref0
        case injOpt of Just i -> writeIORef (iFull i) False; Nothing -> return ()
        let ia = case injOpt of Just i -> IInj i; Nothing -> INone
        found <- getpath ia store (Str refp)
        case found of
          VNoval -> return s_mt
          Str s -> return (if s == "__NULL__" then "null" else s)
          VFunc _ -> return s_mt
          _ -> jsonEncode False Nothing found
      case injOpt of
        Just i -> do writeIORef (iFull i) True; h <- readIORef (iHandler i); h i (Str out) v store
        Nothing -> return (Str out)

-- ---------------------------------------------------------------------------
-- transform commands
-- ---------------------------------------------------------------------------

-- | @$DELETE@ transform: remove the target key.
transformDelete :: Injector
transformDelete inj _ _ _ = do _ <- injSetval1 inj VNoval; return VNoval

-- | @$COPY@ transform: copy the same-named value from the data.
transformCopy :: Injector
transformCopy inj _ _ _ = do
  ok <- check_placement m_val "COPY" t_any inj
  if not ok then return VNoval
  else do dp <- readIORef (iDparent inj); k <- readIORef (iKey inj); out <- lookup_ dp k; _ <- injSetval1 inj out; return out

-- | @$KEY@ transform: inject the current key.
transformKey :: Injector
transformKey inj _ _ _ = do
  mode <- readIORef (iMode inj)
  if mode /= m_val then return VNoval
  else do
    p <- readIORef (iParent inj)
    keyspec <- lookup_ p (Str s_bkey)
    if not (isNoval keyspec) then do _ <- delprop p (Str s_bkey); dp <- readIORef (iDparent inj); getprop dp keyspec
    else do
      anno <- lookup_ p (Str s_banno)
      fromanno <- lookup_ anno (Str s_key)
      if not (isNoval fromanno) then return fromanno
      else do pa <- readIORef (iPath inj); getelem pa (VNum (-2))

-- | @\`$ANNO\`@ annotation transform.
transformAnno :: Injector
transformAnno inj _ _ _ = do p <- readIORef (iParent inj); _ <- delprop p (Str s_banno); return VNoval

-- | @$MERGE@ transform: merge nodes into the target.
transformMerge :: Injector
transformMerge inj _ _ _ = do
  mode <- readIORef (iMode inj)
  if mode == m_keypre then readIORef (iKey inj)
  else if mode == m_keypost then do
    p <- readIORef (iParent inj); k <- readIORef (iKey inj)
    args0 <- getprop p k
    args <- if islist args0 then return args0 else mkList [args0]
    _ <- injSetval1 inj VNoval
    pc <- clone p
    l1 <- mkList [p]
    l3 <- mkList [pc]
    inner <- mkList [l1, args, l3]
    mergelist <- flatten 1 inner
    _ <- merge mergelist
    readIORef (iKey inj)
  else return VNoval

-- | @$EACH@ transform: expand a template across a collection.
transformEach :: Injector
transformEach inj _ _ store = do
  ok <- check_placement m_val "EACH" t_list inj
  if not ok then return VNoval
  else do
    keys <- readIORef (iKeys inj)
    when (islist keys) $ do _ <- sliceM keys (VNum 0) (VNum 1) True; return ()
    parent <- readIORef (iParent inj)
    sl <- sliceM parent (VNum 1) VNoval False
    res <- injector_args [t_string, t_any] sl
    let err = res !! 0
        srcpath = res !! 1
        child_tm = res !! 2
    if not (isNoval err) then do es <- jsString err; pushErr inj ("$EACH: " ++ es); return VNoval
    else do
      base <- readIORef (iBase inj)
      srcstore <- getpropAlt store store base
      src <- getpath (IInj inj) srcstore srcpath
      path0 <- readIORef (iPath inj)
      tkey <- getelem path0 (VNum (-2))
      nodes <- readIORef (iNodes inj)
      target <- do t <- getelem nodes (VNum (-2)); if isNullish t then getelem nodes (VNum (-1)) else return t
      rvalRef <- newIORef =<< emptyList
      when (isnode src) $ do
        tvall <- case src of
          VList r -> do its <- readIORef r; mapM (\_ -> clone child_tm) its
          VMap m -> do es <- readMap m
                       mapM (\(k, _) -> do cc <- clone child_tm
                                           when (ismap cc) (do anno <- mkMap [(s_key, Str k)]; _ <- setprop cc (Str s_banno) anno; return ())
                                           return cc) es
          _ -> return []
        tvalv <- mkList tvall
        tcurrent <- case src of
          VMap m -> do es <- readIORef m; mkList (map snd es)
          VList r -> do its <- readIORef r; mkList its
          _ -> return src
        when (length tvall > 0) $ do
          path <- readIORef (iPath inj)
          ckey <- getelem path (VNum (-2))
          plist <- listItems path
          tpath <- mkList (if null plist then [] else take (length plist - 1) plist)
          dpathRef <- newIORef [Str s_dtop]
          case srcpath of
            Str sp | sp /= s_mt -> forM_ (splitOn '.' sp) (\pp -> when (pp /= s_mt) (modifyIORef' dpathRef (++ [Str pp])))
            _ -> return ()
          cks <- jsString ckey
          when (not (isNoval ckey)) $ modifyIORef' dpathRef (++ [Str ("$:" ++ cks)])
          tcur0 <- mkMap [(cks, tcurrent)]
          tcurRef <- newIORef tcur0
          tpsz <- size tpath
          when (tpsz > 1) $ do
            pkey <- getelemAlt (Str s_dtop) path (VNum (-3))
            pks <- jsString pkey
            modifyIORef' dpathRef (++ [Str ("$:" ++ pks)])
            tc <- readIORef tcurRef; ntc <- mkMap [(pks, tc)]; writeIORef tcurRef ntc
          ckeyList <- if not (isNoval ckey) then mkList [ckey] else emptyList
          tinj <- injChild inj 0 ckeyList
          writeIORef (iPath tinj) tpath
          nlist <- listItems nodes
          nn <- mkList (if null nlist then [] else take (length nlist - 1) nlist)
          writeIORef (iNodes tinj) nn
          tinjNodes <- readIORef (iNodes tinj); tnsz <- size tinjNodes
          tparent <- if tnsz > 0 then getelem tinjNodes (VNum (-1)) else return VNoval
          writeIORef (iParent tinj) tparent
          when (not (isNoval ckey) && not (isNoval tparent)) $ do _ <- setprop tparent ckey tvalv; return ()
          writeIORef (iIval tinj) tvalv
          dpv <- readIORef dpathRef; dpl <- mkList dpv; writeIORef (iDpath tinj) dpl
          tcur <- readIORef tcurRef; writeIORef (iDparent tinj) tcur
          _ <- inject (IInj tinj) tvalv store
          iv <- readIORef (iIval tinj); writeIORef rvalRef iv
      rval <- readIORef rvalRef
      _ <- setprop target tkey rval
      rsz <- size rval
      if islist rval && rsz > 0 then getelem rval (VNum 0) else return VNoval

-- | @$PACK@ transform: pack a collection into a keyed map.
transformPack :: Injector
transformPack inj _ _ store = do
  ok <- check_placement m_keypre "PACK" t_map inj
  if not ok then return VNoval
  else do
    parent <- readIORef (iParent inj)
    nodes <- readIORef (iNodes inj)
    key <- readIORef (iKey inj)
    argsVal <- getprop parent key
    res <- injector_args [t_string, t_any] argsVal
    let err = res !! 0
        srcpath = res !! 1
        origchildspec = res !! 2
    if not (isNoval err) then do es <- jsString err; pushErr inj ("$PACK: " ++ es); return VNoval
    else do
      path <- readIORef (iPath inj)
      tkey <- getelem path (VNum (-2))
      pathsize <- size path
      target <- do t <- getelem nodes (VNum (fromIntegral (pathsize - 2))); if isNullish t then getelem nodes (VNum (fromIntegral (pathsize - 1))) else return t
      base <- readIORef (iBase inj)
      srcstore <- getpropAlt store store base
      src0 <- getpath (IInj inj) srcstore srcpath
      src <- if not (islist src0)
               then if ismap src0 then do ps <- itemsPairs src0; xs <- mapM (\(k, node) -> do anno <- mkMap [(s_key, Str k)]; _ <- setprop node (Str s_banno) anno; return node) ps; mkList xs
                    else return VNoval
               else return src0
      if isNoval src then return VNoval
      else do
        keypath <- getprop origchildspec (Str s_bkey)
        childspec <- delprop origchildspec (Str s_bkey)
        child <- getpropAlt childspec childspec (Str s_bval)
        tval <- emptyMap
        srcPairs <- itemsPairs src
        forM_ srcPairs $ \(srckey, srcnode) -> do
          k <- if isNoval keypath then return (Str srckey)
               else case keypath of
                 Str kp | s_bt `isPrefixOf` kp -> do em <- emptyMap; dt <- mkMap [(s_dtop, srcnode)]; ls <- mkList [em, store, dt]; mst <- mergeD ls (VNum 1); inject INone (Str kp) mst
                 _ -> getpath (IInj inj) srcnode keypath
          tchild <- clone child
          _ <- setprop tval k tchild
          anno <- getprop srcnode (Str s_banno)
          if isNoval anno then delprop tchild (Str s_banno) >> return () else setprop tchild (Str s_banno) anno >> return ()
        rvalRef <- newIORef =<< emptyMap
        empty <- isempty tval
        when (not empty) $ do
          tsrc <- emptyMap
          srcItems <- listItems src
          forM_ (zip [0 ..] srcItems) $ \(i, node) -> do
            kn <- if isNoval keypath then return (vint i)
                  else case keypath of
                    Str kp | s_bt `isPrefixOf` kp -> do em <- emptyMap; dt <- mkMap [(s_dtop, node)]; ls <- mkList [em, store, dt]; mst <- mergeD ls (VNum 1); inject INone (Str kp) mst
                    _ -> getpath (IInj inj) node keypath
            _ <- setprop tsrc kn node; return ()
          tpath <- sliceM path (VNum (-1)) VNoval False
          ckey <- getelem path (VNum (-2))
          dpathRef <- newIORef [Str s_dtop]
          case srcpath of
            Str sp -> forM_ (splitOn '.' sp) (\pp -> when (pp /= s_mt) (modifyIORef' dpathRef (++ [Str pp])))
            _ -> return ()
          cks <- jsString ckey
          modifyIORef' dpathRef (++ [Str ("$:" ++ cks)])
          tcur0 <- mkMap [(cks, tsrc)]
          tcurRef <- newIORef tcur0
          tpsz <- size tpath
          when (tpsz > 1) $ do
            pkey <- getelemAlt (Str s_dtop) path (VNum (-3))
            pks <- jsString pkey
            modifyIORef' dpathRef (++ [Str ("$:" ++ pks)])
            tc <- readIORef tcurRef; ntc <- mkMap [(pks, tc)]; writeIORef tcurRef ntc
          ckl <- mkList [ckey]
          tinj <- injChild inj 0 ckl
          writeIORef (iPath tinj) tpath
          nn <- sliceM nodes (VNum (-1)) VNoval False
          writeIORef (iNodes tinj) nn
          tnodes <- readIORef (iNodes tinj); tparent <- getelem tnodes (VNum (-1))
          writeIORef (iParent tinj) tparent
          writeIORef (iIval tinj) tval
          dpv <- readIORef dpathRef; dpl <- mkList dpv; writeIORef (iDpath tinj) dpl
          tcur <- readIORef tcurRef; writeIORef (iDparent tinj) tcur
          _ <- inject (IInj tinj) tval store
          iv <- readIORef (iIval tinj); writeIORef rvalRef iv
        rval <- readIORef rvalRef
        _ <- setprop target tkey rval
        return VNoval

-- | @$REF@ transform: resolve a reference within the store.
transformRef :: Injector
transformRef inj _ _ store = do
  mode <- readIORef (iMode inj)
  if mode /= m_val then return VNoval
  else do
    parent <- readIORef (iParent inj)
    refpath <- lookup_ parent (VNum 1)
    keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
    specFunc <- getprop store (Str s_dspec)
    case specFunc of
      VFunc f -> do
        spec <- f inj VNoval "" VNoval
        ipath <- readIORef (iPath inj)
        -- A relative path starts where this slot is, so .x is a sibling.
        dpath <- slice ipath (VNum 1) (VNum (-2))
        dparent <- getpath INone spec dpath
        let refinj = IDef ((defaultInjDef VNoval) { dDpath = dpath, dDparent = dparent })
        found <- getpath refinj spec refpath
        -- A chain of references that comes back to a path it has named names nothing.
        let cycles seen next
              | not (islist next) = return False
              | otherwise = do
                  hd <- lookup_ next (VNum 0)
                  if not (vStrEq hd "`$REF`") then return False
                  else do
                    np <- lookup_ next (VNum 1)
                    hit <- or <$> mapM (deepEqual np) seen
                    if hit then return True else getpath refinj spec np >>= cycles (np : seen)
        cyclic <- cycles [refpath] found
        let refv = if cyclic then VNoval else found
        hasSubRef <- newIORef False
        when (isnode refv) $ do _ <- walk (Just (\_ v2 _ _ -> do when (vStrEq v2 "`$REF`") (writeIORef hasSubRef True); return v2)) Nothing VNoval refv; return ()
        -- A recursive reference stops where the data does.
        tval <- getpath INone store =<< sliceM ipath (VNum (-1)) VNoval False
        hasSub <- readIORef hasSubRef
        rval <- if not hasSub || not (isNoval tval) then clone refv else return VNoval
        -- The enclosing loop injects the referenced spec in this list's place, so
        -- neither this pass nor this element leaves a value for modify to check.
        grandparent <- injSetval 2 inj rval
        prior <- readIORef (iPrior inj)
        case prior of
          Just p -> do
            writeIORef (iModify p) Nothing
            when (islist grandparent || not (isNoval rval)) $ do pk <- readIORef (iKeyi p); writeIORef (iKeyi p) (pk - 1)
          Nothing -> return ()
        return skip
      _ -> return VNoval

-- ---------------------------------------------------------------------------
-- formatters / transform_format / transform_apply / transform
-- ---------------------------------------------------------------------------

-- | @String(v)@ used by the transform formatters (@null@ prints as @"null"@).
jsstr :: Value -> IO String
jsstr v = case v of
  VNull -> return "null"
  VBool b -> return (if b then "true" else "false")
  _ -> jsString v

-- | JavaScript's @Number(v)@ over a scalar: NaN where it holds no number.
jsNumber :: Value -> Double
jsNumber v = case v of
  VNum n -> n
  VBool b -> if b then 1 else 0
  Str s -> textNumber (L.dropWhileEnd isSpace (dropWhile isSpace s))
  _ -> 0 / 0

-- | The whole of a text as a number. 'readMaybe' wants a digit on both sides of
-- a point, so it is given one.
textNumber :: String -> Double
textNumber t = case t of
  "" -> 0
  '0' : c : ds@(_ : _)
    | c `elem` "xX" && all isHexDigit ds -> radixNumber 4 ds
    | c `elem` "oO" && all isOctDigit ds -> radixNumber 3 ds
    | c `elem` "bB" && all (`elem` "01") ds -> radixNumber 1 ds
  '-' : ds -> negate (decimal ds)
  '+' : ds -> decimal ds
  _ -> decimal t
  where
    decimal "Infinity" = 1 / 0
    decimal ds =
      let (whole, afterWhole) = span isDigit ds
          (part, afterPart) = case afterWhole of
            '.' : rest -> span isDigit rest
            _ -> ("", afterWhole)
          power = case afterPart of
            "" -> Just "0"
            e : rest | e `elem` "eE" -> exponentOf rest
            _ -> Nothing
      in case power of
        Just p | not (null whole && null part) ->
          fromMaybe (0 / 0) (readMaybe ("0" ++ whole ++ "." ++ part ++ "0e" ++ p))
        _ -> 0 / 0
    exponentOf ds = case ds of
      '-' : rest | digits rest -> Just ds
      '+' : rest | digits rest -> Just rest
      _ | digits ds -> Just ds
      _ -> Nothing
    digits ds = not (null ds) && all isDigit ds

-- | The digits after a @0x@, @0o@ or @0b@, rounded once however many there are.
radixNumber :: Int -> String -> Double
radixNumber bits = go 0 1
  where
    base = shiftL 1 bits :: Int
    go :: Int -> Double -> String -> Double
    go n scale ds = case ds of
      [] -> fromIntegral n * scale
      d : rest
        | n < shiftL 1 56 -> go (n * base + digitToInt d) scale rest
        | digitToInt d == 0 -> go n (scale * fromIntegral base) rest
        | otherwise -> go (n .|. 1) (scale * fromIntegral base) rest

-- | A @$FORMAT@ value formatter.
type Formatter = Value -> Value -> IO Value

-- | Table of named @$FORMAT@ value formatters.
formatterTbl :: [(String, Formatter)]
formatterTbl =
  [ ("identity", \_ v -> return v)
  , ("upper", \_ v -> if isnode v then return v else do s <- jsstr v; return (Str (map toUpper s)))
  , ("lower", \_ v -> if isnode v then return v else do s <- jsstr v; return (Str (map toLower s)))
  , ("string", \_ v -> if isnode v then return v else do s <- jsstr v; return (Str s))
  , ("number", \_ v -> if isnode v then return v
                       else let n = jsNumber v in return (VNum (if isNaN n then 0 else n)))
  , ("integer", \_ v -> if isnode v then return v
                        else let n = jsNumber v in return (VNum (if isNaN n || isInfinite n then 0 else fromIntegral (truncate n :: Integer))))
  , ("concat", \k v -> if isNoval k && islist v
                       then do iv <- itemsV v (\(_, x) -> if isnode x then Str s_mt else Str (jsstrPure x)); s <- join iv (Str s_mt) False; return (Str s)
                       else return v)
  ]

-- | Decide whether a directive fires on the current key-pre\/key-post\/value pass.
check_placement :: Int -> String -> Int -> Inj -> IO Bool
check_placement modes ijname parenttypes inj = do
  modenum <- readIORef (iMode inj)
  if (modes .&. modenum) == 0 then do
    let allowed = L.filter (\m -> (modes .&. m) /= 0) [m_keypre, m_keypost, m_val]
        placements = intercalate "," (map (\m -> if m == m_val then "value" else "key") allowed)
        cur = if modenum == m_val then "value" else "key"
    errs <- readIORef (iErrs inj); esz <- size errs
    _ <- setprop errs (VNum (fromIntegral esz)) (Str ("$" ++ ijname ++ ": invalid placement as " ++ cur ++ ", expected: " ++ placements ++ "."))
    return False
  else do
    ie <- isempty (VNum (fromIntegral parenttypes))
    if not ie then do
      p <- readIORef (iParent inj)
      let ptype = typify p
      if (parenttypes .&. ptype) == 0 then do
        errs <- readIORef (iErrs inj); esz <- size errs
        _ <- setprop errs (VNum (fromIntegral esz)) (Str ("$" ++ ijname ++ ": invalid placement in parent " ++ typename ptype ++ ", expected: " ++ typename parenttypes ++ "."))
        return False
      else return True
    else return True

-- | Collect the argument values a custom injector declares it needs.
injector_args :: [Int] -> Value -> IO [Value]
injector_args argtypes args = do
  let numargs = length argtypes
  foundRef <- newIORef (replicate (1 + numargs) VNoval)
  let go [] = return ()
      go ((argi, at):rest) = do
        arg <- lookup_ args (VNum (fromIntegral argi))
        let argtype = typify arg
        if (at .&. argtype) == 0 then do
          s <- stringifyMax arg (VNum 22)
          modifyIORef' foundRef (setAt 0 (Str ("invalid argument: " ++ s ++ " (" ++ typename argtype ++ " at position " ++ show (1 + argi) ++ ") is not of type: " ++ typename at ++ ".")))
        else do modifyIORef' foundRef (setAt (1 + argi) arg); go rest
  go (zip [0 ..] argtypes)
  readIORef foundRef

-- | Build the child injection state a custom injector operates on.
inject_child :: Value -> Value -> Inj -> IO Inj
inject_child child store inj = do
  prior <- readIORef (iPrior inj)
  cinjRef <- newIORef inj
  case prior of
    Just pr -> do
      pprior <- readIORef (iPrior pr)
      case pprior of
        Just pp -> do
          pkeyi <- readIORef (iKeyi pr); pkeys <- readIORef (iKeys pr)
          c <- injChild pp pkeyi pkeys
          writeIORef (iIval c) child
          cp <- readIORef (iParent c); prk <- readIORef (iKey pr); _ <- setprop cp prk child
          writeIORef cinjRef c
        Nothing -> do
          ikeyi <- readIORef (iKeyi inj); ikeys <- readIORef (iKeys inj)
          c <- injChild pr ikeyi ikeys
          writeIORef (iIval c) child
          cp <- readIORef (iParent c); ik <- readIORef (iKey inj); _ <- setprop cp ik child
          writeIORef cinjRef c
    Nothing -> return ()
  cinj <- readIORef cinjRef
  _ <- inject (IInj cinj) child store
  return cinj

-- | @$FORMAT@ transform: format a value via a named formatter.
transformFormat :: Injector
transformFormat inj _ _ store = do
  keys <- readIORef (iKeys inj); _ <- sliceM keys (VNum 0) (VNum 1) True
  mode <- readIORef (iMode inj)
  if mode /= m_val then return VNoval
  else do
    parent <- readIORef (iParent inj)
    name <- lookup_ parent (VNum 1)
    child <- lookup_ parent (VNum 2)
    path <- readIORef (iPath inj)
    tkey <- getelem path (VNum (-2))
    nodes <- readIORef (iNodes inj)
    target <- do t <- getelem nodes (VNum (-2)); if isNullish t then getelem nodes (VNum (-1)) else return t
    cinj <- inject_child child store inj
    resolved <- readIORef (iIval cinj)
    nameKey <- jsString name
    let formatter = if (t_function .&. typify name) > 0
          then Just (\k vv -> case name of { VFunc f -> do { ks <- jsString k; f dummyInj vv ks VNoval }; _ -> return vv })
          else lookup nameKey formatterTbl
    case formatter of
      Nothing -> do ns <- stringify name; pushErr inj ("$FORMAT: unknown format: " ++ ns ++ "."); return VNoval
      Just f -> do
        out <- walk (Just (\k vv _ _ -> f k vv)) Nothing VNoval resolved
        _ <- setprop target tkey out
        return out

-- | @$APPLY@ transform: apply a named transform.
transformApply :: Injector
transformApply inj _ _ store = do
  ok <- check_placement m_val "APPLY" t_list inj
  if not ok then return VNoval
  else do
    parent <- readIORef (iParent inj)
    sl <- sliceM parent (VNum 1) VNoval False
    res <- injector_args [t_function, t_any] sl
    let err = res !! 0
        applyFn = res !! 1
        child = if length res > 2 then res !! 2 else VNoval
    if not (isNoval err) then do errs <- readIORef (iErrs inj); esz <- size errs; es <- jsString err; _ <- setprop errs (VNum (fromIntegral esz)) (Str ("$APPLY: " ++ es)); return VNoval
    else do
      path <- readIORef (iPath inj); tkey <- getelem path (VNum (-2))
      nodes <- readIORef (iNodes inj); target <- do t <- getelem nodes (VNum (-2)); if isNullish t then getelem nodes (VNum (-1)) else return t
      cinj <- inject_child child store inj
      resolved <- readIORef (iIval cinj)
      out <- case applyFn of VFunc f -> f cinj resolved "" store; _ -> return VNoval
      _ <- setprop target tkey out
      return out

-- | The default 'InjDef' used when the public API is called with 'INone'.
defaultInjDef :: Value -> InjDef
defaultInjDef errs = InjDef
  { dMeta = VNoval, dExtra = VNoval, dErrs = errs, dModify = Nothing, dHandler = Nothing
  , dBase = VNoval, dDparent = VNoval, dDpath = VNoval, dKey = VNoval }

-- | Run the transform engine: build output from a spec mirroring the shape, pulling from data via @\`...\`@.
transform :: InjArg -> Value -> Value -> IO Value
transform injarg dat spec0 = do
  let origspec = spec0
  spec <- clone spec0
  let extra = case injarg of IDef d -> dExtra d; _ -> VNoval
      collect = case injarg of IDef d -> not (isNoval (dErrs d)); _ -> False
  errs <- case injarg of IDef d | collect -> return (dErrs d); _ -> emptyList
  extraTransforms <- emptyMap
  extraData <- emptyMap
  when (not (isNoval extra)) $ do
    ps <- itemsPairs extra
    forM_ ps $ \(k, vv) -> if s_ds `isPrefixOf` k then setprop extraTransforms (Str k) vv >> return () else setprop extraData (Str k) vv >> return ()
  edEmpty <- isempty extraData
  dc <- clone dat
  -- Without extra data the clone is already a private copy, so no merge.
  dataClone <- if edEmpty then return dc else do
    ec <- clone extraData
    merge =<< mkList [ec, dc]
  store <- emptyMap
  let put k vv = setprop store (Str k) vv >> return ()
  put s_dtop dataClone
  put s_dspec (VFunc (\_ _ _ _ -> return origspec))
  put "$BT" (VFunc (\_ _ _ _ -> return (Str s_bt)))
  put "$DS" (VFunc (\_ _ _ _ -> return (Str s_ds)))
  put "$WHEN" (VFunc (\_ _ _ _ -> return (Str "1970-01-01T00:00:00.000Z")))
  put "$DELETE" (VFunc transformDelete)
  put "$COPY" (VFunc transformCopy)
  put "$KEY" (VFunc transformKey)
  put "$ANNO" (VFunc transformAnno)
  put "$MERGE" (VFunc transformMerge)
  put "$EACH" (VFunc transformEach)
  put "$PACK" (VFunc transformPack)
  put "$REF" (VFunc transformRef)
  put "$FORMAT" (VFunc transformFormat)
  put "$APPLY" (VFunc transformApply)
  etPairs <- itemsPairs extraTransforms
  forM_ etPairs $ \(k, vv) -> put k vv
  put s_derrs errs
  let idef0 = defaultInjDef errs
      idef = case injarg of
        IDef d -> idef0 { dMeta = dMeta d, dModify = dModify d, dHandler = dHandler d, dBase = dBase d }
        _ -> idef0
  out <- inject (IDef idef) spec store
  esz <- size errs
  when (esz > 0 && not collect) $ do j <- join errs (Str " | ") False; throwIO (StructError j)
  return out

-- ---------------------------------------------------------------------------
-- validate
-- ---------------------------------------------------------------------------

-- | Append a validation error message to the injection state.
pushErr :: Inj -> String -> IO ()
pushErr inj msg = do errs <- readIORef (iErrs inj); esz <- size errs; _ <- setprop errs (VNum (fromIntegral esz)) (Str msg); return ()

-- | Format the standard "invalid type" validation error message.
invalidTypeMsg :: Value -> String -> Int -> Value -> String -> IO String
invalidTypeMsg path needtype vt v _whence = do
  vs <- if isNullish v then return "no value" else stringify v
  psz <- size path
  fieldPart <- if psz > 1 then do p <- pathifyFull path (VNum 1) VNoval False; return ("field " ++ p ++ " to be ") else return ""
  let typePart = if not (isNullish v) then typename vt ++ s_viz else ""
  return ("Expected " ++ fieldPart ++ needtype ++ ", but found " ++ typePart ++ vs ++ ".")

-- | @$STRING@ validation rule.
validateString :: Injector
validateString inj _ _ _ = do
  dp <- readIORef (iDparent inj); k <- readIORef (iKey inj)
  out <- lookup_ dp k
  let t = typify out
  if (t_string .&. t) == 0 then do path <- readIORef (iPath inj); m <- invalidTypeMsg path s_string t out "V1010"; pushErr inj m; return out
  else if vStrEq out s_mt then do path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) VNoval False; pushErr inj ("Empty string at " ++ p); return out
  else return out

-- | Type-checking validation rule (@$NUMBER@, @$BOOLEAN@, ...).
validateType :: Injector
validateType inj _ refstr _ = do
  let tname = if length refstr > 1 then map toLower (drop 1 refstr) else "any"
      idx = fromMaybe (-1) (findIndex (== tname) typenameTbl)
      typev0 = if idx >= 0 then shiftL 1 (31 - idx) else 0
      typev = if tname == s_nil then typev0 .|. t_null else typev0
  dp <- readIORef (iDparent inj); k <- readIORef (iKey inj)
  out <- lookup_ dp k
  let t = typify out
  if (t .&. typev) == 0 then do path <- readIORef (iPath inj); m <- invalidTypeMsg path tname t out "V1001"; pushErr inj m; return out
  else return out

-- | @$ANY@ validation rule (accept any value).
validateAny :: Injector
validateAny inj _ _ _ = do dp <- readIORef (iDparent inj); k <- readIORef (iKey inj); lookup_ dp k

-- | @$CHILD@ validation rule (validate each child against a template).
validateChild :: Injector
validateChild inj _ _ _ = do
  parent <- readIORef (iParent inj); key <- readIORef (iKey inj); path <- readIORef (iPath inj); keys <- readIORef (iKeys inj)
  mode <- readIORef (iMode inj)
  if mode == m_keypre then do
    childtm <- getprop parent key
    pkey <- getelem path (VNum (-2))
    dp <- readIORef (iDparent inj)
    tval <- getprop dp pkey
    if isNoval tval then do
      em <- emptyMap; eks <- keysof em
      forM_ eks $ \ckey -> do cc <- clone childtm; _ <- setprop parent (Str ckey) cc; ksz <- size keys; _ <- setprop keys (VNum (fromIntegral ksz)) (Str ckey); return ()
      _ <- delprop parent key; return VNoval
    -- validation reports the mismatch, once.
    else if not (ismap tval) then return VNoval
    else do
      tks <- ownKeys inj tval
      forM_ tks $ \ckey -> do cc <- clone childtm; _ <- setprop parent (Str ckey) cc; ksz <- size keys; _ <- setprop keys (VNum (fromIntegral ksz)) (Str ckey); return ()
      _ <- delprop parent key; return VNoval
  else if mode == m_val then do
    childtm <- getprop parent (VNum 1)
    if not (islist parent) then do pushErr inj "Invalid $CHILD as value"; return VNoval
    else do
      dp <- readIORef (iDparent inj)
      if isNoval dp then case parent of VList r -> writeIORef r [] >> return VNoval; _ -> return VNoval
      else if not (islist dp) then do
        psz <- size parent; writeIORef (iKeyi inj) psz; return dp
      else do
        ps <- itemsPairs dp
        forM_ ps $ \(k, _) -> do cc <- clone childtm; _ <- setprop parent (Str k) cc; return ()
        n <- size dp
        case parent of { VList r -> do { a <- readIORef r; writeIORef r (take (min n (length a)) a) }; _ -> return () }
        -- NOTE: modifying inj! This extends the child value loop in inject
        -- to cover every cloned child.
        ksz0 <- size keys
        psz3 <- size parent
        forM_ [ksz0 .. psz3 - 1] $ \ckeyI -> do ksz <- size keys; _ <- setprop keys (VNum (fromIntegral ksz)) (Str (strkey (VNum (fromIntegral ckeyI)))); return ()
        -- Restart the child value loop at the first element (the loop
        -- increments keyI on resume) so that the first element is also
        -- validated against the child template.
        writeIORef (iKeyi inj) (-1)
        -- SKIP leaves the cloned child template in place at the first
        -- element so the resumed loop can validate it.
        return skip
  else return VNoval

-- | @$REST@ validation rule: the members a spec does not name. The map form is
-- a key, the list form a tuple's last item; each places clones of its spec for
-- the loop to check.
validateRest :: Injector
validateRest inj _ _ _ = do
  parent <- readIORef (iParent inj); key <- readIORef (iKey inj); path <- readIORef (iPath inj); keys <- readIORef (iKeys inj)
  mode <- readIORef (iMode inj)
  if mode == m_keypre then do
    resttm <- lookup_ parent key
    pkey <- getelem path (VNum (-2))
    dp <- readIORef (iDparent inj)
    tval <- getprop dp pkey
    when (ismap tval) $ do
      tks <- ownKeys inj tval
      forM_ tks $ \ckey -> do
        present <- listItems keys
        when (not (any (`vStrEq` ckey) present)) $ do
          cc <- clone resttm; _ <- setprop parent (Str ckey) cc
          ksz <- size keys; _ <- setprop keys (VNum (fromIntegral ksz)) (Str ckey); return ()
    _ <- injSetval1 inj VNoval
    return VNoval
  else do
    prior <- readIORef (iPrior inj)
    keyi <- readIORef (iKeyi inj)
    tuple <- maybe (return VNoval) (readIORef . iParent) prior
    case prior of
      Just p | mode == m_val && islist tuple && keyi == 0 -> do
        ksz <- size keys; writeIORef (iKeyi inj) ksz
        writeIORef (iModify p) Nothing
        pkey <- readIORef (iKey p)
        dlist <- readIORef (iDparent p)
        numitems <- if islist dlist then size dlist else return 0
        case listKey pkey of
          Just slot | fromIntegral numitems <= slot -> do _ <- injSetval 2 inj VNoval; return ()
          slot -> do
            resttm <- lookup_ parent (VNum 1)
            forM_ (maybe [] (\s -> [fromIntegral s .. numitems - 1]) slot) $ \i -> do
              cc <- clone resttm; _ <- setprop tuple (VNum (fromIntegral i)) cc; return ()
            pkeys <- readIORef (iKeys p)
            pksz <- size pkeys
            forM_ [pksz .. numitems - 1] $ \i -> do
              n <- size pkeys; _ <- setprop pkeys (VNum (fromIntegral n)) (Str (strkey (VNum (fromIntegral i)))); return ()
            pk <- readIORef (iKeyi p); writeIORef (iKeyi p) (pk - 1)
        return skip
      _ -> do
        sl <- slice path (VNum 1) VNoval
        m <- restmsg sl " must be the last element of an array."
        pushErr inj m
        return VNoval

-- | The message for a misplaced @$REST@ at a path.
restmsg :: Value -> String -> IO String
restmsg path problem = do p <- pathify path; return ("The $REST validator at field " ++ p ++ problem)

-- | @\`$EXACT\`@ validation rule (value must equal exactly).
validateExact :: Injector
validateExact inj _ _ _ = do
  mode <- readIORef (iMode inj)
  if mode == m_val then do
    parent <- readIORef (iParent inj); keyi <- readIORef (iKeyi inj)
    if not (islist parent) || keyi /= 0 then do path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False; pushErr inj ("The $EXACT validator at field " ++ p ++ " must be the first element of an array."); return VNoval
    else do
      cval <- slotVal inj
      keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
      -- Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
      _ <- injSetval 2 inj cval
      path <- readIORef (iPath inj); psz <- size path; sl <- sliceM path (VNum 0) (VNum (fromIntegral (psz - 1))) False; writeIORef (iPath inj) sl
      tvals <- sliceM parent (VNum 1) VNoval False
      tsz <- size tvals
      if tsz == 0 then do path2 <- readIORef (iPath inj); p <- pathifyFull path2 (VNum 1) (VNum 1) False; pushErr inj ("The $EXACT validator at field " ++ p ++ " must have at least one argument."); return skip
      else do
        tvItems <- listItems tvals
        matched <- anyM (`deepEqual` cval) tvItems
        when (not matched) $ do
          ps <- itemsPairs tvals
          descs <- mapM (\(_, x) -> stringify x) ps
          let valdesc = replaceTransformNames (intercalate ", " descs)
          path3 <- readIORef (iPath inj); psz3 <- size path3
          m <- invalidTypeMsg path3 ((if psz3 > 1 then "" else "value ") ++ "exactly equal to " ++ (if tsz == 1 then "" else "one of ") ++ valdesc) (typify cval) cval "V0110"
          pushErr inj m
        return skip
  else do p <- readIORef (iParent inj); k <- readIORef (iKey inj); _ <- delprop p k; return VNoval

-- | @\`$NOF\`@ validation rule: count the specs that admit the value, as
-- @[\`$NOF\`, count, spec, ...]@, where count is an integer, or a map holding
-- min, max or both.
validateNof :: Injector
validateNof inj _ _ store = validateCount inj store "$NOF" True

-- | @\`$ALL\`@ validation rule: every spec admits the value, as @[\`$ALL\`, spec, ...]@.
validateAll :: Injector
validateAll inj _ _ store = validateCount inj store "$ALL" False

-- | The counting list directives. Without a count, every spec has to admit.
validateCount :: Inj -> Value -> String -> Bool -> IO Value
validateCount inj store name counted = do
  mode <- readIORef (iMode inj)
  parent <- readIORef (iParent inj); keyi <- readIORef (iKeyi inj)
  if mode /= m_val then return VNoval
  else if not (islist parent) || keyi /= 0 then do
    path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False
    pushErr inj ("The " ++ name ++ " validator at field " ++ p ++ " must be the first element of an array.")
    return VNoval
  else do
    cval <- slotVal inj
    keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
    -- Replace the directive's list with the data value. Each return is SKIP, so
    -- that inject leaves the detached list alone and validates nothing in it.
    _ <- injSetval 2 inj cval
    path <- readIORef (iPath inj); sl <- sliceM path (VNum (-1)) VNoval False; writeIORef (iPath inj) sl
    count <- if counted then lookup_ parent (VNum 1) else return VNoval
    tvals <- sliceM parent (VNum (if counted then 2 else 1)) VNoval False
    tvItems <- listItems tvals
    let numtvals = fromIntegral (length tvItems) :: Double
    p <- pathifyFull sl (VNum 1) VNoval False
    let field = "The " ++ name ++ " validator at field " ++ p
    if numtvals == 0 then pushErr inj (field ++ (if counted then " must have a count and" else " must have") ++ " at least one argument.")
    else do
      (lo, hi, countdesc) <- if counted then nofCount count numtvals else return (numtvals, numtvals, Just "all")
      case countdesc of
        Nothing -> do cs <- stringify count; pushErr inj (field ++ " has an invalid count: " ++ cs ++ ".")
        Just desc -> do
          -- Stop once the specs left cannot change the verdict.
          let decided admitted left = hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi)
              trial admitted ts = case ts of
                (tval : rest) | not (decided admitted (fromIntegral (length ts))) -> do
                  ok <- admits cval tval inj store VNoval
                  trial (if ok then admitted + 1 else admitted) rest
                _ -> return admitted
          admitted <- trial 0 tvItems
          when (admitted < lo || hi < admitted) $ do
            ps <- itemsPairs tvals
            descs <- mapM (\(_, x) -> stringify x) ps
            let valdesc = replaceTransformNames (intercalate ", " descs)
            path2 <- readIORef (iPath inj)
            m <- invalidTypeMsg path2 (desc ++ " of " ++ valdesc) (typify cval) cval "V0310"
            pushErr inj m
    return skip

-- | @\`$LEN\`@ validation rule: the value's length is within a bound, as
-- @[\`$LEN\`, bound, spec?]@, where the bound is as for a @$NOF@ count. A
-- string's length is in code points.
validateLen :: Injector
validateLen inj _ _ store = validateBound inj store "$LEN"

-- | @\`$RANGE\`@ validation rule: the value is a number within a bound, as
-- @[\`$RANGE\`, bound, spec?]@, where the bound holds min or gt, max or lt, or
-- one of each.
validateRange :: Injector
validateRange inj _ _ store = validateBound inj store "$RANGE"

validateLike :: Injector
validateLike inj _ _ store = validateBound inj store "$LIKE"

-- | The bounding list directives: a bound or pattern, then at most one spec that also admits.
validateBound :: Inj -> Value -> String -> IO Value
validateBound inj store name = do
  mode <- readIORef (iMode inj)
  parent <- readIORef (iParent inj); keyi <- readIORef (iKeyi inj)
  if mode /= m_val then return VNoval
  else if not (islist parent) || keyi /= 0 then do
    path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False
    pushErr inj ("The " ++ name ++ " validator at field " ++ p ++ " must be the first element of an array.")
    return VNoval
  else do
    cval <- slotVal inj
    keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
    -- As for the counting directives: SKIP keeps inject off the detached list.
    _ <- injSetval 2 inj cval
    path <- readIORef (iPath inj); sl <- sliceM path (VNum (-1)) VNoval False; writeIORef (iPath inj) sl
    p <- pathifyFull sl (VNum 1) VNoval False
    psz <- size parent
    let field = "The " ++ name ++ " validator at field " ++ p
        nargs = psz - 1
        islen = name == "$LEN"
        islike = name == "$LIKE"
        argname = if islike then "pattern" else "bound"
    if nargs < 1 || 2 < nargs then pushErr inj (field ++ " must have a " ++ argname ++ " and at most one spec.")
    else do
      bound <- lookup_ parent (VNum 1)
      let like = if islike then likeRe bound else Nothing
          likedesc = case (bound, like) of { (Str pat, Just _) -> Just ("like /" ++ pat ++ "/"); _ -> Nothing }
      (lo, hi, bdesc) <- if islen then lenBound bound
        else if islike then return (0, 0, likedesc)
        else do { d <- rangeDesc bound; return (0, 0, d) }
      case bdesc of
        Nothing -> do bs <- stringify bound; pushErr inj (field ++ " has an invalid " ++ argname ++ ": " ++ bs ++ ".")
        Just desc -> do
          let ctype = typify cval
          spec <- lookup_ parent (VNum 2)
          admitted <- if nargs == 2 then admits cval spec inj store VNoval else return True
          path2 <- readIORef (iPath inj)
          if not admitted then do
            sd <- stringify spec
            m <- invalidTypeMsg path2 (replaceTransformNames sd) ctype cval "V0410"
            pushErr inj m
          else if (if islen then t_string .|. t_list .|. t_map else if islike then t_string else t_number) .&. ctype == 0 then do
            m <- invalidTypeMsg path2 (if islen then "string, list or map" else if islike then s_string else "number") ctype cval "V0420"
            pushErr inj m
          else do
            -- size counts a String's Chars, which are code points.
            inbound <- if islen
              then do len <- fromIntegral <$> (if ismap cval then length <$> ownKeys inj cval else size cval); return (lo <= len && (hi == -1 || len <= hi))
              else if islike then return (case (like, cval) of { (Just re, Str s) -> Vregex.test re s; _ -> False })
              else inRange bound cval
            when (not inbound) $ do
              psz2 <- size path2
              m <- invalidTypeMsg path2 ((if psz2 > 1 then "" else "value ") ++ desc) ctype cval "V0430"
              pushErr inj m
    return skip

-- | The bounds of a @$LEN@ bound, with -1 for no maximum, and the words for
-- it, which are absent when the bound is invalid.
lenBound :: Value -> IO (Double, Double, Maybe String)
lenBound bound = do
  (lo, hi, countdesc) <- nofCount bound (-1)
  let desc
        | lo == hi = numToString lo
        | hi == -1 = "at least " ++ numToString lo
        | lo == 0 = "at most " ++ numToString hi
        | otherwise = numToString lo ++ " to " ++ numToString hi
  return $ case countdesc of
    Nothing -> (0, 0, Nothing)
    Just _ -> (lo, hi, Just ("of length " ++ desc))

-- | A @$LIKE@ pattern compiled by the port's own regex engine; absent unless
-- it is a string, since that engine reads every string without failing.
likeRe :: Value -> Maybe Vregex.Re
likeRe pat0 = case pat0 of
  Str pat -> Just (Vregex.compile pat)
  _ -> Nothing

-- | The words for a @$RANGE@ bound, which are absent when the bound is invalid.
rangeDesc :: Value -> IO (Maybe String)
rangeDesc bound
  | not (ismap bound) = return Nothing
  | otherwise = do
      mn <- lookup_ bound (Str "min"); mx <- lookup_ bound (Str "max")
      gt <- lookup_ bound (Str "gt"); lt <- lookup_ bound (Str "lt")
      bsz <- size bound
      let lower = if isNoval mn then gt else mn
          upper = if isNoval mx then lt else mx
          isnum n = isNoval n || (t_number .&. typify n) > 0
          num n = case n of VNum x -> x; _ -> 0
          valid = bsz > 0
            && bsz == length (L.filter (not . isNoval) [mn, mx, gt, lt])
            && (isNoval mn || isNoval gt)
            && (isNoval mx || isNoval lt)
            && all isnum [mn, mx, gt, lt]
            && (isNoval lower || isNoval upper || num lower <= num upper)
          part a awords b bwords
            | not (isNoval a) = Str . (awords ++) <$> stringify a
            | not (isNoval b) = Str . (bwords ++) <$> stringify b
            | otherwise = return VNoval
      if not valid then return Nothing
      else do
        parts <- sequence [part mn "at least " gt "greater than ", part mx "at most " lt "less than "]
        pl <- mkList parts
        Just <$> join pl (Str " and ") False

-- | A number within a valid @$RANGE@ bound.
inRange :: Value -> Value -> IO Bool
inRange bound val = do
  mn <- lookup_ bound (Str "min"); mx <- lookup_ bound (Str "max")
  gt <- lookup_ bound (Str "gt"); lt <- lookup_ bound (Str "lt")
  let num n = case n of VNum x -> x; _ -> 0 / 0
      v = num val
  return ((isNoval mn || num mn <= v) && (isNoval mx || v <= num mx)
    && (isNoval gt || num gt < v) && (isNoval lt || v < num lt))

-- | @\`$KEYS\`@ validation rule: every key of the data map is admitted by a
-- spec, as @{ \`$KEYS\`: spec }@.
validateKeys :: Injector
validateKeys inj _ _ store = do
  mode <- readIORef (iMode inj); path <- readIORef (iPath inj)
  if mode /= m_keypre then do m <- keyonlyMsg "$KEYS" path; pushErr inj m; return VNoval
  else do
    parent <- readIORef (iParent inj); key <- readIORef (iKey inj)
    keyspec <- lookup_ parent key
    pkey <- getelem path (VNum (-2))
    dp <- readIORef (iDparent inj)
    tval <- getprop dp pkey
    when (ismap tval) $ do
      cks <- ownKeys inj tval
      forM_ cks $ \ckey -> do
        ok <- admits (Str ckey) keyspec inj store VNoval
        when (not ok) $ do
          p <- pathifyFull path (VNum 1) (VNum 1) False
          sd <- specDesc keyspec
          pushErr inj ("Expected key " ++ ckey ++ " at field " ++ p ++ " to match " ++ sd ++ ".")
    _ <- injSetval1 inj VNoval
    return VNoval

-- | @\`$MATCH\`@ validation rule: the unnamed keys a pattern finds, as
-- @{ \`$MATCH\`: { pattern: spec, ... } }@. Each gets a clone of its
-- pattern's spec, or of every one that finds it under @$ALL@.
validateMatch :: Injector
validateMatch inj _ _ _ = do
  mode <- readIORef (iMode inj); path <- readIORef (iPath inj)
  if mode /= m_keypre then do m <- keyonlyMsg "$MATCH" path; pushErr inj m; return VNoval
  else do
    parent <- readIORef (iParent inj); key <- readIORef (iKey inj); keys <- readIORef (iKeys inj)
    matchtm <- lookup_ parent key
    pkey <- getelem path (VNum (-2))
    dp <- readIORef (iDparent inj)
    tval <- getprop dp pkey
    p <- pathifyFull path (VNum 1) (VNum 1) False
    let field = "The $MATCH validator at field " ++ p
    _ <- injSetval1 inj VNoval
    -- Patterns name keys, so the map is closed even when they find none.
    prior <- readIORef (iPrior inj)
    forM_ prior $ \pr -> writeIORef (iNamed pr) True
    if not (ismap matchtm) then pushErr inj (field ++ " must be a map of patterns.")
    else do
      pats <- keysof matchtm
      let likes = map (likeRe . Str) pats
      case [pat | (pat, Nothing) <- zip pats likes] of
        (bad : _) -> pushErr inj (field ++ " has an invalid pattern: " ++ bad ++ ".")
        [] -> when (ismap tval) $ do
          cks <- ownKeys inj tval
          forM_ cks $ \ckey -> do
            present <- listItems keys
            when (not (any (`vStrEq` ckey) present)) $ do
              found <- fmap concat $ forM (zip pats likes) $ \(pat, like) ->
                case like of
                  Just re | Vregex.test re ckey -> do s <- lookup_ matchtm (Str pat); c <- clone s; return [c]
                  _ -> return []
              when (not (null found)) $ do
                placed <- case found of [one] -> return one; _ -> mkList (Str "`$ALL`" : found)
                _ <- setprop parent (Str ckey) placed
                ksz <- size keys; _ <- setprop keys (VNum (fromIntegral ksz)) (Str ckey); return ()
    return VNoval

-- | @\`$DEFS\`@ validation rule: definitions a @$REF@ can name, which the data
-- is never matched against, as @{ \`$DEFS\`: { name: spec, ... } }@.
validateDefs :: Injector
validateDefs inj _ _ _ = do
  mode <- readIORef (iMode inj)
  if mode /= m_keypre then do path <- readIORef (iPath inj); m <- keyonlyMsg "$DEFS" path; pushErr inj m; return VNoval
  else do _ <- injSetval1 inj VNoval; return VNoval

-- | The message for a key-only checker used anywhere but as a key.
keyonlyMsg :: String -> Value -> IO String
keyonlyMsg name path = do
  p <- pathifyFull path (VNum 1) VNoval False
  return ("The " ++ name ++ " validator at field " ++ p ++ " must be a key of a map.")

-- | A spec as an error message shows it.
specDesc :: Value -> IO String
specDesc spec = replaceTransformNames <$> stringify spec

-- | @\`$CONTAINS\`@ validation rule: the number of a list's items that a spec
-- admits is within a count, as @[\`$CONTAINS\`, count, spec]@, where the count
-- is as for @$NOF@.
validateContains :: Injector
validateContains inj _ _ store = validateItems inj store "$CONTAINS"

-- | @\`$UNIQUE\`@ validation rule: no two of a list's items are equal, as
-- @[\`$UNIQUE\`]@. With a key, no two of its map items hold equal values
-- there, as @[\`$UNIQUE\`, key]@.
validateUnique :: Injector
validateUnique inj _ _ store = validateItems inj store "$UNIQUE"

-- | The list directives that read a list's items.
validateItems :: Inj -> Value -> String -> IO Value
validateItems inj store name = do
  mode <- readIORef (iMode inj)
  parent <- readIORef (iParent inj); keyi <- readIORef (iKeyi inj)
  if mode /= m_val then return VNoval
  else if not (islist parent) || keyi /= 0 then do
    path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False
    pushErr inj ("The " ++ name ++ " validator at field " ++ p ++ " must be the first element of an array.")
    return VNoval
  else do
    cval <- slotVal inj
    keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
    -- As for the counting directives: SKIP keeps inject off the detached list.
    _ <- injSetval 2 inj cval
    path <- readIORef (iPath inj); sl <- sliceM path (VNum (-1)) VNoval False; writeIORef (iPath inj) sl
    p <- pathifyFull sl (VNum 1) VNoval False
    psz <- size parent
    let field = "The " ++ name ++ " validator at field " ++ p
        nargs = psz - 1
        contains = name == "$CONTAINS"
    if (if contains then nargs /= 2 else 1 < nargs) then
      pushErr inj (field ++ (if contains then " must have a count and one spec." else " must have at most one key."))
    else do
      arg <- lookup_ parent (VNum 1)
      citems <- if islist cval then listItems cval else return []
      let numitems = length citems
      (lo, hi, countdesc) <- if contains then nofCount arg (fromIntegral numitems) else return (0, 0, Just s_mt)
      let validarg
            | contains = countdesc /= Nothing
            | otherwise = nargs == 0 || (case arg of Str s -> s /= s_mt; _ -> False)
      if not validarg then do
        as <- stringify arg
        pushErr inj (field ++ " has an invalid " ++ (if contains then "count" else "key") ++ ": " ++ as ++ ".")
      else if not (islist cval) then do
        m <- invalidTypeMsg sl s_list (typify cval) cval "V0510"
        pushErr inj m
      else if contains then do
        tval <- lookup_ parent (VNum 2)
        -- Stop once the items left cannot change the verdict.
        let decided admitted left = hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi)
            trial admitted is = case is of
              (item : rest) | not (decided admitted (fromIntegral (length is))) -> do
                ok <- admits item tval inj store VNoval
                trial (if ok then admitted + 1 else admitted) rest
              _ -> return admitted
        admitted <- trial 0 citems
        when (admitted < lo || hi < admitted) $ do
          sd <- specDesc tval
          let needtype = "a list containing " ++ fromMaybe "" countdesc ++ " of " ++ sd
          m <- invalidTypeMsg sl needtype (typify cval) cval "V0520"
          pushErr inj m
      else do
        -- The values to compare, and the item each came from. With a key, an
        -- item that lacks it is not compared.
        let ukey = if nargs == 0 then Nothing else (case arg of Str s -> Just s; _ -> Nothing)
        pairs <- fmap concat $ forM (zip [0 :: Int ..] citems) $ \(iI, item) -> case ukey of
          Nothing -> return [(item, iI)]
          Just k
            | not (ismap item) -> do
                ipath <- do its <- listItems sl; mkList (its ++ [Str (show iI)])
                m <- invalidTypeMsg ipath s_map (typify item) item "V0610"
                pushErr inj m
                return []
            | otherwise -> do
                uv <- lookup_ item (Str k)
                return (if isNoval uv then [] else [(uv, iI)])
        let candidates = [(a, b) | bI <- [1 .. length pairs - 1], aI <- [0 .. bI - 1], let a = pairs !! aI, let b = pairs !! bI]
            firstEqual cs = case cs of
              [] -> return Nothing
              ((a, b) : rest) -> do eq <- deepEqual (fst a) (fst b); if eq then return (Just (a, b)) else firstEqual rest
        dup <- firstEqual candidates
        forM_ dup $ \((_, aI), (bv, bI)) -> do
          bs <- stringify bv
          pushErr inj ("Expected unique " ++ fromMaybe "items" ukey ++ " at field " ++ p ++ ", but " ++ show aI ++ " and " ++ show bI ++ " are both: " ++ bs ++ ".")
    return skip

-- | @\`$IF\`@ validation rule: the spec a condition picks, as
-- @[\`$IF\`, cond, then, else?]@, then when the condition admits the value.
-- The condition is read as a select query is.
validateIf :: Injector
validateIf inj _ _ store = do
  mode <- readIORef (iMode inj)
  parent <- readIORef (iParent inj); keyi <- readIORef (iKeyi inj)
  if mode /= m_val then return VNoval
  else if not (islist parent) || keyi /= 0 then do
    path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False
    pushErr inj ("The $IF validator at field " ++ p ++ " must be the first element of an array.")
    return VNoval
  else do
    cval <- slotVal inj
    mprior <- readIORef (iPrior inj)
    psz <- size parent
    let nargs = psz - 1
    keys <- readIORef (iKeys inj); ksz <- size keys; writeIORef (iKeyi inj) ksz
    case mprior of
      Nothing -> return skip
      Just prior
        | nargs < 2 || 3 < nargs -> do
            _ <- injSetval 2 inj cval
            path <- readIORef (iPath inj); p <- pathifyFull path (VNum 1) (VNum 1) False
            pushErr inj ("The $IF validator at field " ++ p ++ " must have a condition, a spec, and at most one other spec.")
            return skip
        | otherwise -> do
            cond <- lookup_ parent (VNum 1)
            admitted <- admitsQuery cval cond inj store
            -- Without an else, a value the condition refuses stands as it is.
            if not admitted && nargs == 2 then do _ <- injSetval 2 inj cval; return skip
            else do
              branch <- clone =<< lookup_ parent (VNum (if admitted then 2 else 3))
              -- The branch takes this list's place and is validated there. Neither
              -- this pass nor this element leaves a value for modify to check.
              writeIORef (iModify prior) Nothing
              pprior <- readIORef (iPrior prior)
              case pprior of
                Nothing -> do
                  -- A root has no enclosing loop to inject the branch, so validate it here.
                  em <- emptyMap; ls <- mkList [em, store]; vstore <- mergeD ls (VNum 1)
                  _ <- setprop vstore (Str s_dtop) cval
                  errs <- readIORef (iErrs inj); meta <- readIORef (iMeta inj)
                  let idef = (defaultInjDef errs) { dExtra = vstore, dMeta = meta }
                  out <- validate (IDef idef) cval branch
                  _ <- injSetval 2 inj out
                  return ()
                Just _ -> do
                  _ <- injSetval 2 inj branch
                  pk <- readIORef (iKeyi prior); writeIORef (iKeyi prior) (pk - 1)
              return skip

-- | The bounds of a @$NOF@ count, and the words for it, which are absent when
-- the count is invalid. Without a max, the bound is the number of specs.
nofCount :: Value -> Double -> IO (Double, Double, Maybe String)
nofCount count numtvals = do
  let isnat n = (t_integer .&. typify n) > 0 && (case n of VNum x -> 0 <= x; _ -> False)
      num n = case n of VNum x -> x; _ -> 0
  if isnat count then do
    let c = num count
    return (c, c, Just (if c == 0 then "none" else "exactly " ++ numToString c))
  else do
    mn <- lookup_ count (Str "min")
    mx <- lookup_ count (Str "max")
    csz <- size count
    let valid = ismap count && csz > 0
          && csz == (if isNoval mn then 0 else 1) + (if isNoval mx then 0 else 1)
          && (isNoval mn || isnat mn)
          && (isNoval mx || isnat mx)
          && (isNoval mn || isNoval mx || num mn <= num mx)
        lo = if isNoval mn then 0 else num mn
        hi = if isNoval mx then numtvals else num mx
        desc
          | isNoval mx = "at least " ++ numToString lo
          | hi == 0 = "none"
          | isNoval mn = "at most " ++ numToString hi
          | lo == hi = "exactly " ++ numToString lo
          | otherwise = numToString lo ++ " to " ++ numToString hi
    return (if valid then (lo, hi, Just desc) else (0, 0, Nothing))

-- | A spec admits a value when validating the value against it finds no error
-- and gives back the value as it is.
admits :: Value -> Value -> Inj -> Value -> Value -> IO Bool
admits val spec inj store meta0 = do
  terrs <- emptyList
  em <- emptyMap; ls <- mkList [em, store]; vstore <- mergeD ls (VNum 1)
  _ <- setprop vstore (Str s_dtop) val
  meta <- if isNoval meta0 then readIORef (iMeta inj) else return meta0
  let idef = (defaultInjDef terrs) { dExtra = vstore, dMeta = meta }
  out <- validate (IDef idef) val spec
  tesz <- size terrs
  if tesz /= 0 then return False else do tg <- tagged meta val; keepsTagged val out tg

-- | A condition admits a value as a select query would: its maps are open and
-- its literals are what the value has to equal.
admitsQuery :: Value -> Value -> Inj -> Value -> IO Bool
admitsQuery val cond inj store = do
  query <- clone cond
  openQuery query
  meta0 <- readIORef (iMeta inj)
  em <- emptyMap; ls <- mkList [em, meta0]; meta <- mergeD ls (VNum 1)
  _ <- setprop meta (Str s_bexact) (VBool True)
  admits val query inj store meta

-- | The keys of a data map that are its own. The @$KEY@ that select tags a
-- record with is not one of the record's, though a query can still name it.
ownKeys :: Inj -> Value -> IO [String]
ownKeys inj val = do
  ks <- keysof val
  meta <- readIORef (iMeta inj)
  tg <- tagged meta val
  return (if tg then L.filter (/= s_dkey) ks else ks)

-- | A value is the record select tagged when it equals the one meta holds.
-- No part of a record equals the whole, so a map inside it never is.
tagged :: Value -> Value -> IO Bool
tagged meta val = do
  record <- getprop meta (Str s_bkey)
  hk <- haskey val (Str s_dkey)
  if isNoval record || not hk then return False else deepEqual val record

-- | Every member the value has is in the output, unchanged. A member only the
-- output has is a default the spec supplied, and is ignored. So is the tag of
-- a tagged record, which a closed spec passes over and does not give back.
keeps :: Value -> Value -> IO Bool
keeps val out = keepsTagged val out False

keepsTagged :: Value -> Value -> Bool -> IO Bool
keepsTagged val out tg
  | isNoval val = return True
  | (t_list .|. t_map) .&. typify val == 0 || islist val /= islist out || not (isnode out) = deepEqual val out
  | otherwise = do
      ks <- keysof val
      andM (map (\k -> if tg && s_dkey == k then return True else do v <- lookup_ val (Str k); o <- lookup_ out (Str k); keeps v o) ks)

-- | JSON equality: numbers by value, lists in order, maps by key in any order.
-- A node or a function equals itself whatever it holds.
deepEqual :: Value -> Value -> IO Bool
deepEqual a b = case (a, b) of
  (VNoval, VNoval) -> return True
  (VNull, VNull) -> return True
  (VBool x, VBool y) -> return (x == y)
  (VNum x, VNum y) -> return (x == y)
  (Str x, Str y) -> return (x == y)
  (VFunc f, VFunc g) -> do sf <- makeStableName =<< evaluate f; sg <- makeStableName =<< evaluate g; return (sf == sg)
  (VSentinel x, VSentinel y) -> return (x == y)
  (VList x, VList y)
    | x == y -> return True
    | otherwise -> do xs <- readIORef x; ys <- readIORef y; if length xs /= length ys then return False else andM (zipWith deepEqual xs ys)
  (VMap x, VMap y)
    | x == y -> return True
    | otherwise -> do
        ks <- keysof a; ks2 <- keysof b
        if ks /= ks2 then return False
        else andM (map (\k -> do va <- lookup_ a (Str k); vb <- lookup_ b (Str k); deepEqual va vb) ks)
  _ -> return False

-- | The data value at a list directive's slot. The directive's own dparent was
-- read with 'getprop', which reports a stored null as absent.
slotVal :: Inj -> IO Value
slotVal inj = do
  prior <- readIORef (iPrior inj)
  case prior of
    Nothing -> readIORef (iDparent inj)
    Just p -> do dp <- readIORef (iDparent p); k <- readIORef (iKey p); lookup_ dp k

-- | Names a validate spec may use besides its checkers: those of transform that
-- it keeps, and @$OPEN@.
validateNames :: [String]
validateNames = ["$TOP", "$SPEC", "$BT", "$DS", "$WHEN", "$ANNO", "$REF", "$FORMAT", "$APPLY", "$OPEN"]

-- | @R_CHECKER_NAME@: a dollar sign then capitals, nothing else.
isCheckerName :: String -> Bool
isCheckerName ('$' : rest) = not (null rest) && all (\c -> c >= 'A' && c <= 'Z') rest
isCheckerName _ = False

-- | @R_COMMAND_FULL@: a checker name and any digits, in backticks, nothing else.
isCommand :: String -> Bool
isCommand ('`' : '$' : rest) = tl /= rest && dropWhile isDigit tl == "`"
  where tl = dropWhile (\c -> c >= 'A' && c <= 'Z') rest
isCommand _ = False

-- | Report each checker the spec names that validate lacks, and each misplaced
-- @$REST@. The arguments of @$EXACT@ are literals. The flag: the spec is a
-- list's last item.
checkNames :: Value -> Value -> [Value] -> Value -> Bool -> IO ()
checkNames spec store path errs isLast = case refName spec of
  Just name -> do
    unknown <- unknownName name store
    if unknown then do
      p <- pathify =<< mkList path
      push ("Unknown validator " ++ name ++ " at field " ++ p ++ ".")
    else when (name == "$REST") $ restAt " must be the last element of an array."
  Nothing -> do
    first <- lookup_ spec (VNum 0)
    let hd = if islist spec then refName first else Nothing
    if hd == Just "$EXACT" then return ()
    else if hd == Just "$REST" then do
      ssz <- size spec
      if not isLast then restAt " must be the last element of an array."
      else when (ssz /= 2) $ restAt " must have exactly one spec."
      sp1 <- lookup_ spec (VNum 1)
      checkNames sp1 store (path ++ [VNum 1]) errs False
    else do
      rest <- lookup_ spec (Str restkey)
      child0 <- lookup_ spec (Str "`$CHILD`")
      when (ismap spec && not (isNoval child0)) $ do
        when (not (isNoval rest)) $ restAt " cannot be used with $CHILD."
        match <- lookup_ spec (Str "`$MATCH`")
        when (not (isNoval match)) $ do
          p <- pathify =<< mkList path
          push ("The $MATCH validator at field " ++ p ++ " cannot be used with $CHILD.")
      lastkey <- if islist spec then do ssz <- size spec; return (Just (strkey (VNum (fromIntegral (ssz - 1))))) else return Nothing
      ks <- keysof spec
      forM_ ks $ \k -> do
        when (ismap spec && k /= restkey) $ checkNames (Str k) store path errs False
        child <- lookup_ spec (Str k)
        checkNames child store (path ++ [Str k]) errs (lastkey == Just k)
  where
    restkey = "`$REST`"
    push msg = do esz <- size errs; _ <- setprop errs (VNum (fromIntegral esz)) (Str msg); return ()
    restAt problem = do p <- mkList path; m <- restmsg p problem; push m

-- | The name a whole-string reference gives, when it is a checker name in any case.
refName :: Value -> Maybe String
refName (Str s) = case injectionFull s of
  Just name | isCheckerName (map toUpper name) -> Just name
  _ -> Nothing
refName _ = Nothing

-- | Unknown: undefined and upper case, or a defined name in another case. A
-- null in the store disables a name.
unknownName :: String -> Value -> IO Bool
unknownName name store = do
  let known n = if n `elem` validateNames then return True else not . isNullish <$> lookup_ store (Str n)
      upper = map toUpper name
  kn <- known name
  if kn then return False
  else if upper == name then return True
  else known upper

-- | The 'ModifyFn' that runs shape validation as the transform mutates.
validation :: ModifyFn
validation pval key parent inj = do
  when (not (is_skip pval)) $ do
    meta <- readIORef (iMeta inj)
    exact <- getpropAlt (VBool False) meta (Str s_bexact)
    dp <- readIORef (iDparent inj)
    cval <- getprop dp key
    let exactB = case exact of VBool True -> True; _ -> False
    when (not ((not exactB) && isNoval cval)) $ do
      let ptype = typify pval
      pjs <- jsString pval
      -- Skip only a whole command: any other text that holds a $ is compared.
      when (not ((t_string .&. ptype) > 0 && isCommand pjs)) $ do
        let ctype = typify cval
        path <- readIORef (iPath inj)
        if ptype /= ctype && not (isNoval pval) then do m <- invalidTypeMsg path (typename ptype) ctype cval "V0010"; pushErr inj m
        else if ismap cval then
          if not (ismap pval) then do m <- invalidTypeMsg path (typename ptype) ctype cval "V0020"; pushErr inj m
          else do
            ckeys <- ownKeys inj cval
            pkeys <- keysof pval
            bopenV <- getprop pval (Str s_bopen)
            named <- readIORef (iNamed inj)
            -- Only a spec written as {} is open, even if named keys resolved away.
            if (not (null pkeys) || named) && not (vIsTrue bopenV) then do
              badkeys <- filterM (\ck -> do lk <- lookup_ pval (Str ck); return (isNoval lk)) ckeys
              when (not (null badkeys)) $ do p <- pathifyFull path (VNum 1) VNoval False; pushErr inj ("Unexpected keys at field " ++ p ++ s_viz ++ intercalate ", " badkeys)
            else do
              ls <- mkList [pval, cval]; _ <- merge ls
              when (isnode pval) (delprop pval (Str s_bopen) >> return ())
        else if islist cval then
          if not (islist pval) then do m <- invalidTypeMsg path (typename ptype) ctype cval "V0030"; pushErr inj m
          else do
            psz <- size pval
            csz <- size cval
            if 0 < psz then do
              -- Closed list, so reject items past the end of the shape.
              let badkeys = [strkey (VNum (fromIntegral i)) | i <- [psz .. csz - 1]]
              when (not (null badkeys)) $ do p <- pathifyFull path (VNum 1) VNoval False; pushErr inj ("Unexpected keys at field " ++ p ++ s_viz ++ intercalate ", " badkeys)
            else do
              -- Empty spec list [] means list can be open (any items).
              ls <- mkList [pval, cval]; _ <- merge ls; return ()
        else if exactB then do
          eqb <- deepEqual cval pval
          when (not eqb) $ do
            psz <- size path
            pathmsg <- if psz > 1 then do p <- pathifyFull path (VNum 1) VNoval False; return ("at field " ++ p ++ ": ") else return ""
            cjs <- jsString cval; pjs2 <- jsString pval
            pushErr inj ("Value " ++ pathmsg ++ cjs ++ " should equal " ++ pjs2 ++ ".")
        else do _ <- setprop parent key cval; return ()

-- | Injector handler used while validating.
validateHandler :: Injector
validateHandler inj v refstr store = do
  mode <- readIORef (iMode inj)
  own <- readIORef (iIval inj)
  -- Only a value's reference in backticks leads to metadata: a plain text is its own ref.
  let plain = case own of Str s -> s == refstr; _ -> False
      found = if mode == m_val && not plain then metaPathMatch refstr else Nothing
  case found of
    Just (_, g2, _) -> do
      if g2 == "=" then do l <- mkList [Str s_bexact, v]; _ <- injSetval1 inj l; return () else do _ <- injSetval1 inj v; return ()
      writeIORef (iKeyi inj) (-1)
      return skip
    Nothing -> injectHandler inj v refstr store

-- | Validate data against a shape, collecting errors; returns the (possibly defaulted) value.
validate :: InjArg -> Value -> Value -> IO Value
validate injarg dat spec = do
  let extra = case injarg of IDef d -> dExtra d; _ -> VNoval
      collect = case injarg of IDef d -> not (isNoval (dErrs d)); _ -> False
  errs <- case injarg of IDef d | collect -> return (dErrs d); _ -> emptyList
  base <- emptyMap
  let put k vv = setprop base (Str k) vv >> return ()
  forM_ ["$DELETE", "$COPY", "$KEY", "$META", "$MERGE", "$EACH", "$PACK"] (\k -> put k VNull)
  put "$STRING" (VFunc validateString)
  forM_ ["$NUMBER", "$INTEGER", "$DECIMAL", "$BOOLEAN", "$NULL", "$NIL", "$MAP", "$LIST", "$FUNCTION", "$INSTANCE"] (\k -> put k (VFunc validateType))
  put "$ANY" (VFunc validateAny)
  put "$CHILD" (VFunc validateChild)
  put "$EXACT" (VFunc validateExact)
  put "$NOF" (VFunc validateNof)
  put "$ALL" (VFunc validateAll)
  put "$LEN" (VFunc validateLen)
  put "$RANGE" (VFunc validateRange)
  put "$LIKE" (VFunc validateLike)
  put "$REST" (VFunc validateRest)
  put "$KEYS" (VFunc validateKeys)
  put "$MATCH" (VFunc validateMatch)
  put "$CONTAINS" (VFunc validateContains)
  put "$UNIQUE" (VFunc validateUnique)
  put "$IF" (VFunc validateIf)
  put "$DEFS" (VFunc validateDefs)
  extraMap <- if isNoval extra then emptyMap else return extra
  errMap <- mkMap [(s_derrs, errs)]
  ls <- mkList [base, extraMap, errMap]; store <- mergeD ls (VNum 1)
  meta <- case injarg of IDef d | not (isNoval (dMeta d)) -> return (dMeta d); _ -> emptyMap
  bex <- getpropAlt (VBool False) meta (Str s_bexact); _ <- setprop meta (Str s_bexact) bex
  let idef = (defaultInjDef errs) { dMeta = meta, dExtra = store, dModify = Just validation, dHandler = Just validateHandler }
  -- A spec that names an unknown checker validates nothing.
  numerrs <- size errs
  checkNames spec store [] errs False
  esz0 <- size errs
  out <- if numerrs < esz0 then clone dat else transform (IDef idef) dat spec
  esz <- size errs
  when (esz > 0 && not collect) $ do j <- join errs (Str " | ") False; throwIO (StructError j)
  return out

-- ---------------------------------------------------------------------------
-- select
-- ---------------------------------------------------------------------------

-- | @$AND@ query operator.
selectAnd :: Injector
selectAnd inj _ _ store = do
  mode <- readIORef (iMode inj)
  when (mode == m_keypre) $ do
    parent <- readIORef (iParent inj); key <- readIORef (iKey inj)
    terms <- getprop parent key
    path <- readIORef (iPath inj); ppath <- sliceM path (VNum (-1)) VNoval False
    point <- getpath INone store ppath
    em <- emptyMap; ls <- mkList [em, store]; vstore <- mergeD ls (VNum 1)
    _ <- setprop vstore (Str s_dtop) point
    ps <- itemsPairs terms
    forM_ ps $ \(_, term) -> do
      terrs <- emptyList
      meta <- readIORef (iMeta inj)
      let idef = (defaultInjDef terrs) { dExtra = vstore, dMeta = meta }
      _ <- validate (IDef idef) point term
      tesz <- size terrs
      when (tesz /= 0) $ do pp <- pathify ppath; sp <- stringify point; st <- stringify terms; pushErr inj ("AND:" ++ pp ++ cross ++ sp ++ " fail:" ++ st)
    gkey <- getelem path (VNum (-2))
    nodes <- readIORef (iNodes inj); gp <- getelem nodes (VNum (-2))
    _ <- setprop gp gkey point; return ()
  return VNoval

-- | @$OR@ query operator.
selectOr :: Injector
selectOr inj _ _ store = do
  mode <- readIORef (iMode inj)
  when (mode == m_keypre) $ do
    parent <- readIORef (iParent inj); key <- readIORef (iKey inj)
    terms <- getprop parent key
    path <- readIORef (iPath inj); ppath <- sliceM path (VNum (-1)) VNoval False
    point <- getpath INone store ppath
    em <- emptyMap; ls <- mkList [em, store]; vstore <- mergeD ls (VNum 1)
    _ <- setprop vstore (Str s_dtop) point
    doneRef <- newIORef False
    ps <- itemsPairs terms
    forM_ ps $ \(_, term) -> do
      done <- readIORef doneRef
      when (not done) $ do
        terrs <- emptyList
        meta <- readIORef (iMeta inj)
        let idef = (defaultInjDef terrs) { dExtra = vstore, dMeta = meta }
        _ <- validate (IDef idef) point term
        tesz <- size terrs
        when (tesz == 0) $ do
          gkey <- getelem path (VNum (-2))
          nodes <- readIORef (iNodes inj); gp <- getelem nodes (VNum (-2))
          _ <- setprop gp gkey point; writeIORef doneRef True
    done <- readIORef doneRef
    when (not done) $ do pp <- pathify ppath; sp <- stringify point; st <- stringify terms; pushErr inj ("OR:" ++ pp ++ cross ++ sp ++ " fail:" ++ st)
  return VNoval

-- | @$NOT@ query operator.
selectNot :: Injector
selectNot inj _ _ store = do
  mode <- readIORef (iMode inj)
  when (mode == m_keypre) $ do
    parent <- readIORef (iParent inj); key <- readIORef (iKey inj)
    term <- getprop parent key
    path <- readIORef (iPath inj); ppath <- sliceM path (VNum (-1)) VNoval False
    point <- getpath INone store ppath
    em <- emptyMap; ls <- mkList [em, store]; vstore <- mergeD ls (VNum 1)
    _ <- setprop vstore (Str s_dtop) point
    terrs <- emptyList
    meta <- readIORef (iMeta inj)
    let idef = (defaultInjDef terrs) { dExtra = vstore, dMeta = meta }
    _ <- validate (IDef idef) point term
    tesz <- size terrs
    when (tesz == 0) $ do pp <- pathify ppath; sp <- stringify point; st <- stringify term; pushErr inj ("NOT:" ++ pp ++ cross ++ sp ++ " fail:" ++ st)
    gkey <- getelem path (VNum (-2))
    nodes <- readIORef (iNodes inj); gp <- getelem nodes (VNum (-2))
    _ <- setprop gp gkey point; return ()
  return VNoval

-- | Text beside text compares as text, anything else as numbers. A null bound is 0.
jsCmp :: Value -> Value -> (Double -> Double -> Bool) -> Bool
jsCmp a b op = case (a, b) of
  (Str s, Str t) -> op (case compare (map rank s) (map rank t) of LT -> -1; EQ -> 0; GT -> 1) 0
  (_, VNoval) -> op (jsNumber a) 0
  (_, VNull) -> op (jsNumber a) 0
  _ -> op (jsNumber a) (jsNumber b)
  where
    -- In UTF-16 code units, as JavaScript compares text, U+E000 to U+FFFF come
    -- after every other character.
    rank :: Char -> Int
    rank c = let n = fromEnum c in if 0xE000 <= n && n <= 0xFFFF then n + 0x110000 else n

-- | The @$LT@\/@$GT@\/@$LTE@\/@$GTE@\/@$EQ@ comparison query operators.
selectCmp :: Injector
selectCmp inj v refstr store = do
  mode <- readIORef (iMode inj)
  -- The list form of $LIKE is validate's checker; the key form is this operator.
  if mode == m_val && refstr == "$LIKE" then validateLike inj v refstr store
  else do
    when (mode == m_keypre) $ do
      parent <- readIORef (iParent inj); key <- readIORef (iKey inj)
      term <- getprop parent key
      path <- readIORef (iPath inj); gkey <- getelem path (VNum (-2))
      ppath <- sliceM path (VNum (-1)) VNoval False
      point <- getpath INone store ppath
      pass <- case refstr of
        "$GT" -> return (jsCmp point term (>))
        "$LT" -> return (jsCmp point term (<))
        "$GTE" -> return (jsCmp point term (>=))
        "$LTE" -> return (jsCmp point term (<=))
        "$LIKE" -> case term of { Str t -> do { sp <- stringify point; return (Vregex.testStr t sp) }; _ -> return False }
        _ -> return False
      if pass then do nodes <- readIORef (iNodes inj); gp <- getelem nodes (VNum (-2)); _ <- setprop gp gkey point; return ()
      else do pp <- pathify ppath; sp <- stringify point; st <- stringify term; pushErr inj ("CMP: " ++ pp ++ cross ++ sp ++ " fail:" ++ refstr ++ " " ++ st)
    return VNoval

-- | Query a data structure with a by-example selection expression.
select :: Value -> Value -> IO Value
select children0 query =
  if not (isnode children0) then emptyList
  else do
    children <- if ismap children0
      then do ps <- itemsPairs children0; xs <- mapM (\(k, n) -> do _ <- setprop n (Str s_dkey) (Str k); return n) ps; mkList xs
      else do its <- listItems children0; xs <- mapM (\(i, n) -> if ismap n then do _ <- setprop n (Str s_dkey) (vint i); return n else return n) (zip [0 ..] its); mkList xs
    results <- emptyList
    extra <- emptyMap
    forM_ [("$AND", selectAnd), ("$OR", selectOr), ("$NOT", selectNot), ("$GT", selectCmp), ("$LT", selectCmp), ("$GTE", selectCmp), ("$LTE", selectCmp), ("$LIKE", selectCmp)] $ \(k, f) -> setprop extra (Str k) (VFunc f) >> return ()
    q <- clone query
    openQuery q
    citems <- listItems children
    meta <- emptyMap; _ <- setprop meta (Str s_bexact) (VBool True)
    forM_ citems $ \child -> do
      errs <- emptyList
      -- The record whose $KEY is the tag, and no key of its own.
      _ <- setprop meta (Str s_bkey) child
      qc <- clone q
      let idef = (defaultInjDef errs) { dMeta = meta, dExtra = extra }
      _ <- validate (IDef idef) child qc
      esz <- size errs
      when (esz == 0) $ do rsz <- size results; _ <- setprop results (VNum (fromIntegral rsz)) child; return ()
    return results

-- | Open every map in a select query, so a child may hold keys the query does
-- not name, but leave a directive's literals as written: what @$EXACT@
-- compares, and the count or bound of @$NOF@, @$LEN@, @$RANGE@ and
-- @$CONTAINS@. The maps @$MATCH@ and @$DEFS@ hold are not specs, though their
-- members are.
openQuery :: Value -> IO ()
openQuery q = case q of
  VMap _ -> do
    bo <- getpropAlt (VBool True) q (Str s_bopen)
    _ <- setprop q (Str s_bopen) bo
    ps <- itemsPairs q
    forM_ ps $ \(k, v) ->
      if (k == "`$MATCH`" || k == "`$DEFS`") && ismap v
        then do hs <- itemsPairs v; mapM_ (openQuery . snd) hs
        else openQuery v
  VList r -> do
    elems <- readIORef r
    let head' = case elems of (Str s : _) -> s; _ -> ""
        exact = s_bexact == head'
        bounded = head' `elem` ["`$NOF`", "`$LEN`", "`$RANGE`", "`$CONTAINS`"]
    forM_ (zip [0 :: Int ..] elems) $ \(i, v) ->
      when (0 == i || not (exact || (bounded && 1 == i))) (openQuery v)
  _ -> return ()

-- ---------------------------------------------------------------------------
-- builders
-- ---------------------------------------------------------------------------

-- | Build a map node from a flat @[k1, v1, k2, v2, ...]@ value list.
jm :: [Value] -> IO Value
jm kv = do
  m <- emptyMap
  let go [] = return ()
      go (k0:rest) = do
        k <- case k0 of VNull -> return "null"; Str s -> return s; _ -> stringify k0
        let (vv, rest') = case rest of (x:xs) -> (x, xs); [] -> (VNull, [])
        _ <- setprop m (Str k) vv
        go rest'
  go kv
  return m

-- | Build a list node from the given values.
jt :: [Value] -> IO Value
jt = mkList

-- | Alias for 'typename'.
tn :: Int -> String
tn = typename

-- ---------------------------------------------------------------------------
-- condense
-- ---------------------------------------------------------------------------

-- | Raise 'StructError' when the value is a condensed structure, which is immutable.
condenseGuard :: Value -> IO ()
condenseGuard v = do
  c <- iscondensed v
  when c (throwIO (StructError s_condimmutable))

-- | True for a condensed structure of this format version.
iscondensed :: Value -> IO Bool
iscondensed v = case v of
  -- The version must match, not merely be numeric: a future profile would
  -- otherwise be decoded under this one's schema.
  VMap m -> do
    es <- readMap m
    let field k = fromMaybe VNoval (lookup k es)
    return (case (field s_condense, field s_condsym, field s_condnode, field s_condroot) of
      (VNum n, VList _, VList _, VNum _) -> n == condense_version
      _ -> False)
  _ -> return False

-- | Condense a JSON-shaped value into a sorted symbol table and a node table.
-- Pure: the same input gives byte-identical output, on every port.
condense :: Value -> IO Value
condense val = do
  found <- collect val []
  let sym = dedupe (sort found)
      symtab = A.listArray (0, length sym - 1) (map Str sym)
      symref s = vint (condenseBisect symtab s)
  nodesRef <- newIORef []
  countRef <- newIORef (0 :: Int)
  seenRef <- newIORef []
  -- Built post-order and interned on the encoding, so identical subtrees are
  -- already one node by the time a parent references them.
  let intern enc = do
        let key = intercalate "," (map jsstrPure enc)
        seen <- readIORef seenRef
        case lookup key seen of
          Just i -> return i
          Nothing -> do
            i <- readIORef countRef
            modifyIORef' nodesRef (enc :)
            writeIORef countRef (i + 1)
            writeIORef seenRef ((key, i) : seen)
            return i
      build n = case n of
        VMap _ -> do
          pairs <- itemsPairs n
          encs <- mapM (\(k, x) -> do c <- build x; return [symref k, vint c]) pairs
          intern (VNum condense_map : concat encs)
        VList r -> do
          cs <- readIORef r >>= mapM build
          intern (VNum condense_list : map vint cs)
        Str s -> intern [VNum condense_str, symref s]
        VNum x -> intern [VNum condense_num, VNum x]
        VBool True -> intern [VNum condense_true]
        VBool False -> intern [VNum condense_false]
        _ -> intern [VNum condense_null]
  root <- build val
  nodes <- readIORef nodesRef >>= mapM mkList . reverse
  symlist <- mkList (map Str sym)
  nodelist <- mkList nodes
  mkMap [ (s_condense, VNum condense_version), (s_condsym, symlist)
        , (s_condnode, nodelist), (s_condroot, vint root) ]
  where
    collect n acc = case n of
      VMap m -> readMap m >>= foldM (\a (k, x) -> collect x (k : a)) acc
      VList r -> readIORef r >>= foldM (flip collect) acc
      Str s -> return (s : acc)
      _ -> return acc
    dedupe = foldr (\x acc -> case acc of { (y:_) | y == x -> acc; _ -> x : acc }) []

-- | Bisect a sorted symbol table: the string's id, or -1 when it occurs
-- nowhere in the structure, which is itself a fast miss.
condenseBisect :: A.Array Int Value -> String -> Int
condenseBisect sym key = uncurry go (A.bounds sym)
  where
    go lo hi
      | lo > hi = -1
      | otherwise =
          let mid = (lo + hi) `div` 2
          in case sym A.! mid of
               Str s | s == key -> mid
                      | s < key -> go (mid + 1) hi
               _ -> go lo (mid - 1)

-- | One field of a condensed structure ('VNoval' when it has none).
condenseField :: Value -> String -> IO Value
condenseField cond name = case cond of
  VMap m -> fromMaybe VNoval . lookup (T.pack name) <$> readIORef m
  _ -> return VNoval

-- | The items of a list node as an array (empty for anything else).
condenseArray :: Value -> IO (A.Array Int Value)
condenseArray v = do
  xs <- listItems v
  return (A.listArray (0, length xs - 1) xs)

-- | A condensed structure's symbol or node table.
condenseTable :: Value -> String -> IO (A.Array Int Value)
condenseTable cond name = condenseField cond name >>= condenseArray

-- | Element @i@ of an array, or 'VNoval' out of range.
condenseAt :: A.Array Int Value -> Int -> Value
condenseAt a i = let (lo, hi) = A.bounds a in if i >= lo && i <= hi then a A.! i else VNoval

-- | The number of elements in an array.
condenseLen :: A.Array Int Value -> Int
condenseLen a = let (lo, hi) = A.bounds a in hi - lo + 1

-- | A node or symbol index read out of the structure; -1 when it is not one.
condenseIndex :: Value -> Int
condenseIndex v = case v of
  VNum n | n >= 0 && n < 1e15 && isIntegerF n -> truncate n
  _ -> -1

-- | The kind of a node encoding: its first element.
condenseKind :: A.Array Int Value -> Maybe Double
condenseKind e = case condenseAt e 0 of
  VNum k -> Just k
  _ -> Nothing

-- | The root node index of a condensed structure.
condenseRoot :: Value -> IO Int
condenseRoot cond = condenseIndex <$> condenseField cond s_condroot

-- | The encoding of node @idx@ (empty when there is none).
condenseNode :: Value -> Int -> IO (A.Array Int Value)
condenseNode cond idx = do
  node <- condenseTable cond s_condnode
  condenseArray (condenseAt node idx)

-- | The node index of @key@ inside node @idx@, or -1. Touches only this node.
condenseChild :: Value -> Int -> Value -> IO Int
condenseChild cond idx key = do
  e <- condenseNode cond idx
  k <- jsString key
  case condenseKind e of
    _ | not (isPropKey key) -> return (-1)
    Just kind
      | kind == condense_map -> do
          sym <- condenseTable cond s_condsym
          let symid = condenseBisect sym k
              target = fromIntegral symid :: Double
              -- Pairs live at [1,2], [3,4], ... with keys ascending: bisect them.
              go lo hi
                | lo > hi = -1
                | otherwise =
                    let mid = (lo + hi) `div` 2
                    in case condenseAt e (1 + mid * 2) of
                         VNum p | p == target -> condenseIndex (condenseAt e (2 + mid * 2))
                                | p < target -> go (mid + 1) hi
                         _ -> go lo (mid - 1)
          return (if symid < 0 then -1 else go 0 ((condenseLen e - 1) `div` 2 - 1))
      -- A listKey from 0 only, as a JS list lookup: 01, 1e0, " 1", +1 and
      -- -1 miss, so condensing never changes which value a path selects.
      | kind == condense_list ->
          return (case listKey key of
            Just i | 0 <= i && i < toInteger (condenseLen e - 1) ->
              condenseIndex (condenseAt e (1 + fromInteger i))
            _ -> -1)
    _ -> return (-1)

-- | Walk a path from a starting node, returning the node index or -1. A list
-- path is its parts, a string splits on dots, and no path is no parts.
condenseResolve :: Value -> Int -> Value -> IO Int
condenseResolve cond idx path = do
  parts <- case path of
    VList r -> readIORef r
    Str "" -> return []
    Str s -> return (map Str (splitOn '.' s))
    VNoval -> return []
    VNull -> return []
    _ -> do s <- jsString path; return [Str s]
  foldM step idx parts
  where
    step at part
      | at < 0 = return (-1)
      | vStrEq part s_mt = return at
      | otherwise = condenseChild cond at part

-- | Node @idx@ as a fresh, independent tree; 'VNoval' when the node does not exist.
condenseMaterialise :: Value -> Int -> IO Value
condenseMaterialise cond idx = do
  sym <- condenseTable cond s_condsym
  node <- condenseTable cond s_condnode
  let rebuild i = do
        let enc = condenseAt node i
        e <- condenseArray enc
        let at j = condenseAt e j
            n = condenseLen e
        case condenseKind e of
          _ | isNullish enc -> return VNoval
          Just kind
            | kind == condense_map -> do
                es <- foldM (\acc j -> do
                        x <- rebuild (condenseIndex (at (j + 1)))
                        k <- jsString (condenseAt sym (condenseIndex (at j)))
                        return (opPut k x acc)) [] (takeWhile (< n) [1, 3 ..])
                mkMap es
            | kind == condense_list -> mapM (rebuild . condenseIndex . at) [1 .. n - 1] >>= mkList
            | kind == condense_str -> return (condenseAt sym (condenseIndex (at 1)))
            | kind == condense_num -> return (at 1)
            | kind == condense_true -> return (VBool True)
            | kind == condense_false -> return (VBool False)
          _ -> return VNull
  if idx < 0 then return VNoval else rebuild idx

-- | The root of a condensed structure, fully materialised; any other value
-- comes back unchanged. It gives up every benefit of condensing, so prefer a
-- view or a path read.
expand :: Value -> IO Value
expand cond = do
  ok <- iscondensed cond
  if ok then condenseRoot cond >>= condenseMaterialise cond else return cond

-- | The key names of node @idx@, decoding none of its values.
condenseKeys :: Value -> Int -> IO [String]
condenseKeys cond idx = do
  e <- condenseNode cond idx
  let n = condenseLen e
  case condenseKind e of
    Just kind
      | kind == condense_map -> do
          sym <- condenseTable cond s_condsym
          mapM (\j -> jsString (condenseAt sym (condenseIndex (condenseAt e j)))) (takeWhile (< n) [1, 3 ..])
      | kind == condense_list -> return (map show [0 .. n - 2])
    _ -> return []

-- | The pair count of a map node or the length of a list node; 0 for anything else.
condenseSize :: Value -> Int -> IO Int
condenseSize cond idx = do
  e <- condenseNode cond idx
  let n = condenseLen e
  return (case condenseKind e of
    Just kind
      | kind == condense_map -> (n - 1) `div` 2
      | kind == condense_list -> n - 1
    _ -> 0)

-- | A cursor into a condensed structure. Reads resolve by node index and touch
-- only the nodes on the path.
data CondenseView = CondenseView
  { cvGet :: Value -> IO Value        -- ^ the value at a path ('VNoval' for none), materialised
  , cvKeys :: Value -> IO [String]    -- ^ the key names at a path, decoding no values
  , cvHas :: Value -> IO Bool         -- ^ whether a path resolves
  , cvAt :: Value -> IO CondenseView  -- ^ a cursor at a path, sharing this one's 'cvRef' memo
  , cvValue :: IO Value               -- ^ the start node, materialised afresh on every call
  , cvSize :: IO Int                  -- ^ the pair count of a map node or the length of a list node
  , cvExists :: Bool                  -- ^ whether the start node index is non-negative
  , cvRef :: IO Value                 -- ^ one materialisation per node, shared through the memo
  }

-- | The memo 'cvRef' hands out its shared materialisations from, by node index.
type CondenseMemo = IORef [(Int, Value)]

-- | A cursor at the root of a condensed structure, or at no node for any other value.
condenseview :: Value -> IO CondenseView
condenseview cond = do
  ok <- iscondensed cond
  start <- if ok then condenseRoot cond else return (-1)
  memo <- newIORef []
  return (condenseviewAt cond start memo)

-- | A cursor at node @start@, sharing @memo@ with every cursor 'cvAt' derives from it.
condenseviewAt :: Value -> Int -> CondenseMemo -> CondenseView
condenseviewAt cond start memo = CondenseView
  { cvGet = \path -> condenseResolve cond start path >>= condenseMaterialise cond
  , cvKeys = \path -> do
      at <- condenseResolve cond start path
      if at < 0 then return [] else condenseKeys cond at
  , cvHas = \path -> (>= 0) <$> condenseResolve cond start path
  , cvAt = \path -> do
      at <- condenseResolve cond start path
      return (condenseviewAt cond at memo)
  , cvValue = condenseMaterialise cond start
  , cvSize = condenseSize cond start
  , cvExists = start >= 0
  -- Shared on purpose: a mutation is seen by every holder of the node, even
  -- one that reached it by another path, as the structure is a DAG.
  , cvRef = do
      cache <- readIORef memo
      case lookup start cache of
        Just v -> return v
        Nothing -> do
          v <- condenseMaterialise cond start
          modifyIORef' memo ((start, v) :)
          return v
  }
