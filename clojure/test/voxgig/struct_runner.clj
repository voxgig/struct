;; The shared corpus, run on the shared runner.
;;
;; The in-situ runner - a JSON reader, `fix-json`, `canon`/`eqv`, `matchval`,
;; `do-match`, `resolve-args`, `check-result` and `handle-error`, all of it
;; this port's own copy of omni's algorithm - is gone. Every group is driven
;; through voxgig/omni, so this file only says WHICH subject answers each group
;; and with which flags.
;;
;; omni is consumed as a local checkout: the Makefile puts its `src` on the
;; test classpath via $OMNI_HOME. Only the tests use it - `deps.edn` never
;; names it, so nothing published depends on omni (register 4.13).
;;
;; Flags mirror canonical: typescript/test/utility/StructUtility.test.ts.

(ns voxgig.struct-runner
  (:require [voxgig.struct :as s]
            [voxgig.omni.runner :as omni]
            [voxgig.omni.util :as ou]
            [clojure.string :as str])
  (:import [java.util LinkedHashMap ArrayList List Locale Map]))

(def NULLMARK "__NULL__")

;; ---------------------------------------------------------------------------
;; The bridge
;; ---------------------------------------------------------------------------

;; omni's model -> this port's. omni holds persistent Clojure data; this port
;; holds MUTABLE java.util collections, because the canonical algorithm rewrites
;; nodes in place and needs them reference-stable. So this really does copy.
;;
;; ABSENT becomes nil, because that is all this port has - one nil for both
;; canonical `undefined` and JSON null, like the Python, Dart and Lua ports.
;; Where the corpus needs the two apart, `run-set` says it by calling the
;; subject with NO argument rather than with nil; see `safe-call`.
;;
;; An integral number comes back as a Long, not a Double. omni's JSON reader
;; parses every numeric token with Double/parseDouble - reasonable for a model
;; whose only number is "JSON number" - but this port's `typify` answers
;; T_integer or T_decimal from the JVM type, so 36 would classify as a decimal
;; and `getelem(list, 0.0)` would miss its index. This port's own reader chose
;; the JVM type from the token, and the corpus has no integral-with-point
;; literal for the two to disagree on. struct/go's shim needed the same
;; normalisation (voxgig/omni#13).
(defn tostruct [val]
  (cond
    (ou/isabsent val) nil
    (ou/ismap val) (let [m (LinkedHashMap.)]
                     (doseq [[k v] val] (.put m (str k) (tostruct v)))
                     m)
    (ou/islist val) (let [a (ArrayList.)]
                      (doseq [v val] (.add a (tostruct v)))
                      a)
    (and (ou/isnum val) (not (integer? val))
         (== (double val) (Math/rint (double val)))
         (< (Math/abs (double val)) 9007199254740992.0))
    (long val)
    :else val))

;; This port's model -> omni's. A function or the NOARG sentinel has no JSON
;; form and omni only ever stringifies one, so it becomes its own rendering
;; rather than silently collapsing to nil.
(defn toomni [val]
  (cond
    (identical? val s/NOARG) ou/ABSENT
    (s/ismap val) (reduce (fn [out k] (assoc out (str k) (toomni (.get ^Map val k))))
                          (array-map)
                          (.keySet ^Map val))
    (s/islist val) (mapv toomni (vec val))
    (s/isfunc val) "[Function]"
    :else val))

;; ---------------------------------------------------------------------------
;; Result tracking
;; ---------------------------------------------------------------------------

(def ^:dynamic *results* nil)

(defn- record! [group ok? msg]
  (swap! *results* update (if ok? :pass :fail) (fnil conj []) {:group group :msg msg}))

(defn- errmsg [^Throwable err]
  (or (.getMessage err) (str err)))

;; ---------------------------------------------------------------------------
;; Running a group
;; ---------------------------------------------------------------------------

;; Each group is one assertion: omni stops at its first failing entry and
;; reports the index, the entry and both values.
;;
;; The subject is handed omni's arguments converted into this port's mutable
;; nodes, and hands the converted arguments BACK - `match.args` asserts an
;; in-place rewrite in eight of `minor/setpath`'s nine entries and all six of
;; `merge/integrity`. Clojure's own data is immutable and the conversion is a
;; copy either way, so returning them alongside the result (omni's
;; `runsetflags-args`) is the only channel there is. rust, cpp, ocaml, elixir
;; and haskell needed the same entry point for the same reason.
;;
;; The subject is VARIADIC - `(apply subject args)` - so a group can name a
;; library function directly, the way this file always has.
;;
;; A ZERO-ARGUMENT entry (no `in`, no `args`, no `ctx`) reaches here as a
;; single ABSENT cell, and this port answers it by calling the subject with no
;; argument at all. That is the honest reading, and it is the only way a port
;; with one nil for both can separate `{in: null, out: T_null}` from
;; `{out: T_noval}` in `minor/typify`. A function with no nullary arity throws
;; ArityException; nil is right for those (isempty, clone, ...), which is the
;; fallback `safe-call` takes.
(defn- safe-call [subject args]
  (if (empty? args)
    (try (subject) (catch clojure.lang.ArityException _ (subject nil)))
    (apply subject args)))

(defn- zeroarg? [cells]
  (and (= 1 (count cells)) (ou/isabsent (first cells))))

(defn run-set
  ([runpack group node subject] (run-set runpack group node {} subject))
  ([runpack group node flags subject]
   (let [donull (get flags "null" true)
         call (fn [cells]
                (let [args (mapv tostruct cells)
                      res (safe-call subject (if (zeroarg? cells) [] args))]
                  [(mapv toomni args) (toomni res)]))]
     (try
       ((:runsetflags-args runpack) (toomni node) {:null donull :name group} call)
       (record! group true nil)
       (catch Throwable err (record! group false (errmsg err)))))))

;; `merge.basic`, `inject.basic` and `transform.basic` are single entries, not
;; sets, so the runner cannot drive them. Compared here, through omni's own
;; deepequal so the rule is the one every group uses.
(defn run-single [group node actual-fn]
  (try
    (let [expected (.get ^Map node "out")
          actual (actual-fn (.get ^Map node "in"))]
      (if (ou/deepequal (toomni expected) (toomni actual))
        (record! group true nil)
        (record! group false (str "Expected: " (s/stringify expected)
                                  ", got: " (s/stringify actual)))))
    (catch Throwable err (record! group false (errmsg err)))))

;; ---------------------------------------------------------------------------
;; Spec access helpers + field getters
;; ---------------------------------------------------------------------------

(defn- gp [^Map m & ks] (reduce (fn [acc k] (when acc (.get ^Map acc k))) m ks))
(defn- vget [vin k] (when (s/ismap vin) (.get ^Map vin k)))
(defn- vhas [vin k] (and (s/ismap vin) (.containsKey ^Map vin k)))

(defn- omap [& kvs]
  (let [m (LinkedHashMap.)]
    (doseq [[k v] (partition 2 kvs)] (.put m k v))
    m))

;; ---------------------------------------------------------------------------
;; Test groups
;; ---------------------------------------------------------------------------

(declare run-walk-log walk-copy-subject walk-depth-subject)

(defn null-modifier [val key parent & _]
  (cond
    (= val NULLMARK) (s/setprop parent key nil)
    (string? val) (s/setprop parent key (str/replace val NULLMARK "null"))))

(defn run-all [runpack spec]
  (let [minor (gp spec "minor")
        walk (gp spec "walk")
        mergeS (gp spec "merge")
        getpathS (gp spec "getpath")
        injectS (gp spec "inject")
        transformS (gp spec "transform")
        validateS (gp spec "validate")
        selectS (gp spec "select")
        sentinels (gp spec "sentinels")
        regexs (gp spec "regex")
        condenseS (gp spec "condense")
        rs (fn rs
             ([group node subject] (run-set runpack group node {} subject))
             ([group node flags subject] (run-set runpack group node flags subject)))]

    ;; condense
    (rs "condense.condense" (gp condenseS "condense") {"null" false} s/condense)
    (rs "condense.expand" (gp condenseS "expand") {"null" false} s/expand)
    (rs "condense.iscondensed" (gp condenseS "iscondensed") {"null" false} s/iscondensed)

    ;; minor
    (rs "minor.isnode" (gp minor "isnode") s/isnode)
    (rs "minor.ismap" (gp minor "ismap") s/ismap)
    (rs "minor.islist" (gp minor "islist") s/islist)
    (rs "minor.iskey" (gp minor "iskey") {"null" false} s/iskey)
    (rs "minor.strkey" (gp minor "strkey") {"null" false} s/strkey)
    (rs "minor.isempty" (gp minor "isempty") {"null" false} s/isempty)
    (rs "minor.isfunc" (gp minor "isfunc") s/isfunc)
    (rs "minor.clone" (gp minor "clone") {"null" false} s/clone)
    (rs "minor.escre" (gp minor "escre") s/escre)
    (rs "minor.escurl" (gp minor "escurl") s/escurl)
    (rs "minor.stringify" (gp minor "stringify") {"null" false}
        (fn [vin] (if (vhas vin "val") (s/stringify (vget vin "val") (vget vin "max")) (s/stringify))))
    (rs "minor.jsonify" (gp minor "jsonify") {"null" false}
        (fn [vin] (s/jsonify (vget vin "val") (vget vin "flags"))))
    (rs "minor.getelem" (gp minor "getelem") {"null" false}
        (fn [vin] (let [alt (vget vin "alt")]
                    (if (nil? alt) (s/getelem (vget vin "val") (vget vin "key"))
                        (s/getelem (vget vin "val") (vget vin "key") alt)))))
    (rs "minor.delprop" (gp minor "delprop")
        (fn [vin] (s/delprop (vget vin "parent") (vget vin "key"))))
    (rs "minor.size" (gp minor "size") {"null" false} s/size)
    (rs "minor.slice" (gp minor "slice") {"null" false}
        (fn [vin] (s/slice (vget vin "val") (vget vin "start") (vget vin "end"))))
    (rs "minor.pad" (gp minor "pad") {"null" false}
        (fn [vin] (s/pad (vget vin "val") (vget vin "pad") (vget vin "char"))))
    (rs "minor.pathify" (gp minor "pathify") {"null" false}
        (fn [vin] (if (vhas vin "path") (s/pathify (vget vin "path") (vget vin "from"))
                      (s/pathify s/NOARG (vget vin "from")))))
    (rs "minor.items" (gp minor "items") s/items)
    (rs "minor.getprop" (gp minor "getprop") {"null" false}
        (fn [vin] (let [alt (vget vin "alt")]
                    (if (nil? alt) (s/getprop (vget vin "val") (vget vin "key"))
                        (s/getprop (vget vin "val") (vget vin "key") alt)))))
    (rs "minor.setprop" (gp minor "setprop")
        (fn [vin] (s/setprop (vget vin "parent") (vget vin "key") (vget vin "val"))))
    (rs "minor.haskey" (gp minor "haskey") {"null" false}
        (fn [vin] (s/haskey (vget vin "src") (vget vin "key"))))
    (rs "minor.keysof" (gp minor "keysof") s/keysof)
    (rs "minor.join" (gp minor "join") {"null" false}
        (fn [vin] (s/join (vget vin "val") (vget vin "sep") (vget vin "url"))))
    ;; The one group that needs to tell "no argument" from "a null argument":
    ;; the corpus has both `{in: null, out: T_null}` and `{out: T_noval}`.
    ;; omni supplies ABSENT for the second (register 4.12), and `run-set`
    ;; answers it by invoking `(s/typify)` with no argument at all.
    (rs "minor.typify" (gp minor "typify") {"null" false} s/typify)
    (rs "minor.setpath" (gp minor "setpath") {"null" false}
        (fn [vin] (s/setpath (vget vin "store") (vget vin "path") (vget vin "val"))))
    (rs "minor.filter" (gp minor "filter")
        (let [checkmap {"gt3" (fn [n] (> (nth n 1) 3)) "lt3" (fn [n] (< (nth n 1) 3))}]
          (fn [vin] (s/filter (vget vin "val") (get checkmap (vget vin "check"))))))
    (rs "minor.typename" (gp minor "typename") s/typename)
    (rs "minor.flatten" (gp minor "flatten")
        (fn [vin] (s/flatten (vget vin "val") (vget vin "depth"))))

    ;; walk
    (run-walk-log "walk.log" (gp walk "log"))
    (rs "walk.basic" (gp walk "basic")
        (fn [vin] (s/walk vin (fn [_k val _p path]
                                (if (string? val)
                                  (str val "~" (str/join "." (map str (vec path))))
                                  val)))))
    (rs "walk.copy" (gp walk "copy") walk-copy-subject)
    (rs "walk.depth" (gp walk "depth") {"null" false} walk-depth-subject)

    ;; merge
    (run-single "merge.basic" (gp mergeS "basic") (fn [in] (s/merge (s/clone in))))
    (rs "merge.cases" (gp mergeS "cases") s/merge)
    (rs "merge.array" (gp mergeS "array") s/merge)
    (rs "merge.integrity" (gp mergeS "integrity") s/merge)
    (rs "merge.depth" (gp mergeS "depth")
        (fn [vin] (s/merge (vget vin "val") (vget vin "depth"))))

    ;; getpath
    (rs "getpath.basic" (gp getpathS "basic")
        (fn [vin] (s/getpath (vget vin "store") (vget vin "path"))))
    (rs "getpath.relative" (gp getpathS "relative")
        (fn [vin] (let [dpath (vget vin "dpath")
                        dpath (when (string? dpath) (let [a (ArrayList.)] (doseq [x (.split ^String dpath "\\." -1)] (.add a x)) a))
                        injdef (omap "dparent" (vget vin "dparent") "dpath" dpath)]
                    (s/getpath (vget vin "store") (vget vin "path") injdef))))
    (rs "getpath.special" (gp getpathS "special")
        (fn [vin] (s/getpath (vget vin "store") (vget vin "path") (vget vin "inj"))))
    (rs "getpath.handler" (gp getpathS "handler")
        (fn [vin] (let [handler (fn [inj val ref store] (if (s/isfunc val) (val) val))
                        store (omap "$TOP" (vget vin "store") "$FOO" (fn [& _] "foo"))]
                    (s/getpath store (vget vin "path") (omap "handler" handler)))))

    ;; inject
    (run-single "inject.basic" (gp injectS "basic")
                (fn [in] (s/inject (s/clone (.get ^Map in "val")) (s/clone (.get ^Map in "store")))))
    (rs "inject.string" (gp injectS "string")
        (fn [vin] (s/inject (vget vin "val") (vget vin "store")
                            (omap "modify" null-modifier "extra" (vget vin "current")))))
    (rs "inject.deep" (gp injectS "deep")
        (fn [vin] (s/inject (vget vin "val") (vget vin "store"))))

    ;; transform
    (run-single "transform.basic" (gp transformS "basic")
                (fn [in] (s/transform (.get ^Map in "data") (.get ^Map in "spec") (.get ^Map in "store"))))
    (doseq [g ["paths" "cmds" "each" "pack" "ref"]]
      (rs (str "transform." g) (gp transformS g)
          (fn [vin] (s/transform (vget vin "data") (vget vin "spec") (vget vin "store")))))
    (rs "transform.modify" (gp transformS "modify")
        (fn [vin] (s/transform (vget vin "data") (vget vin "spec")
                               (omap "modify" (fn [val key parent inj]
                                                (when (and (some? key) (some? parent) (string? val))
                                                  (s/setprop parent key (str "@" val))))
                                     "extra" (vget vin "store")))))
    (rs "transform.format" (gp transformS "format") {"null" false}
        (fn [vin] (s/transform (vget vin "data") (vget vin "spec"))))
    (rs "transform.apply" (gp transformS "apply")
        (fn [vin] (s/transform (vget vin "data") (vget vin "spec"))))

    ;; validate
    (rs "validate.basic" (gp validateS "basic") {"null" false}
        (fn [vin] (s/validate (vget vin "data") (vget vin "spec"))))
    (doseq [g ["child" "exact"]]
      (rs (str "validate." g) (gp validateS g)
          (fn [vin] (s/validate (vget vin "data") (vget vin "spec")))))
    (rs "validate.invalid" (gp validateS "invalid") {"null" false}
        (fn [vin] (s/validate (vget vin "data") (vget vin "spec"))))
    (rs "validate.special" (gp validateS "special")
        (fn [vin] (s/validate (vget vin "data") (vget vin "spec") (vget vin "inj"))))
    ;; `null: false`, so that a null in these reaches validate as a real nil.
    (doseq [g ["directive" "nof" "all" "len" "range" "like" "rest"
               "keys" "match" "contains" "unique" "if" "defs" "unknown"]]
      (rs (str "validate." g) (gp validateS g) {"null" false}
          (fn [vin] (s/validate (vget vin "data") (vget vin "spec")))))

    ;; select
    (doseq [g ["basic" "operators" "edge" "alts"]]
      (rs (str "select." g) (gp selectS g)
          (fn [vin] (s/select (vget vin "obj") (vget vin "query")))))

    ;; `null: false` keeps a JSON null an ACTUAL nil rather than the NULLMARK
    ;; string, so select sees a present-but-null field.
    (rs "select.nullkey" (gp selectS "nullkey") {"null" false}
        (fn [vin] (s/select (vget vin "obj") (vget vin "query"))))

    ;; regex (parity floor: Go stdlib regexp -- see design/REGEX_API.md)
    (rs "regex.test" (gp regexs "test")
        (fn [vin] (s/re_test (vget vin "pattern") (vget vin "input"))))
    (rs "regex.find" (gp regexs "find")
        (fn [vin] (s/re_find (vget vin "pattern") (vget vin "input"))))
    (rs "regex.find_all" (gp regexs "find_all")
        (fn [vin] (s/re_find_all (vget vin "pattern") (vget vin "input"))))
    (rs "regex.replace" (gp regexs "replace")
        (fn [vin] (s/re_replace (vget vin "pattern") (vget vin "input") (vget vin "replacement"))))
    (rs "regex.escape" (gp regexs "escape")
        (fn [vin] (s/re_escape (vget vin "val"))))

    ;; sentinels
    (rs "sentinels.getprop_unify" (gp sentinels "getprop_unify") {"null" false}
        (fn [vin] (s/getprop (vget vin "val") (vget vin "key") (vget vin "alt"))))
    (rs "sentinels.getelem_absent" (gp sentinels "getelem_absent") {"null" false}
        (fn [vin] (s/getelem (vget vin "val") (vget vin "key") (vget vin "alt"))))
    (rs "sentinels.haskey_unify" (gp sentinels "haskey_unify") {"null" false}
        (fn [vin] (s/haskey (vget vin "val") (vget vin "key"))))
    (rs "sentinels.isempty_unify" (gp sentinels "isempty_unify") {"null" false} s/isempty)
    (rs "sentinels.isnode_unify" (gp sentinels "isnode_unify") {"null" false} s/isnode)
    (rs "sentinels.stringify_null" (gp sentinels "stringify_null") {"null" false}
        (fn [vin] (s/stringify vin)))))

;; ---------------------------------------------------------------------------
;; Special walk subjects
;; ---------------------------------------------------------------------------

(defn run-walk-log [group node]
  (try
    (let [test-data (s/clone node)
          log (ArrayList.)
          walklog (fn [key val parent path]
                    (.add log (str "k=" (if (nil? key) (s/stringify) (s/stringify key))
                                   ", v=" (s/stringify val)
                                   ", p=" (if (nil? parent) (s/stringify) (s/stringify parent))
                                   ", t=" (s/pathify path)))
                    val)]
      (s/walk (.get ^Map test-data "in") walklog)
      (let [expected (s/getprop (.get ^Map test-data "out") "after")]
        (if (ou/deepequal (toomni expected) (toomni log))
          (record! group true nil)
          (record! group false (str "Expected: " (s/stringify expected)
                                    ", got: " (s/stringify log))))))
    (catch Throwable e (record! group false (errmsg e)))))

(defn walk-copy-subject [vin]
  (let [cur (atom (doto (ArrayList.) (.add nil)))]
    (letfn [(walkcopy [key val _parent path]
              (if (nil? key)
                (do (reset! cur (doto (ArrayList.) (.add nil)))
                    (.set ^List @cur 0 (cond (s/ismap val) (LinkedHashMap.) (s/islist val) (ArrayList.) :else val))
                    val)
                (let [i (s/size path)
                      v (if (s/isnode val)
                          (let [^List c @cur]
                            (while (<= (.size c) i) (.add c nil))
                            (let [nv (if (s/ismap val) (LinkedHashMap.) (ArrayList.))]
                              (.set c (int i) nv) nv))
                          val)]
                  (s/setprop (.get ^List @cur (int (dec i))) key v)
                  val)))]
      (s/walk vin {:before walkcopy})
      (.get ^List @cur 0))))

(defn walk-depth-subject [vin]
  (let [state (atom {:top nil :cur nil})]
    (letfn [(copy [key val _parent _path]
              (if (or (nil? key) (s/isnode val))
                (let [child (if (s/islist val) (ArrayList.) (LinkedHashMap.))]
                  (if (nil? key)
                    (swap! state assoc :top child :cur child)
                    (do (s/setprop (:cur @state) key child)
                        (swap! state assoc :cur child))))
                (s/setprop (:cur @state) key val))
              val)]
      (s/walk (vget vin "src") {:before copy :maxdepth (vget vin "maxdepth")})
      (:top @state))))

;; ---------------------------------------------------------------------------
;; condense: what the corpus shape cannot express
;; ---------------------------------------------------------------------------

;; Identity, sharing, laziness and the immutability contract, after canonical's
;; condense-* tests. Each group is a list of named checks, all of which hold.
(defn- checks [group f]
  (try
    (let [failed (vec (for [[label ok] (f) :when (not (true? ok))] label))]
      (record! group (empty? failed) (str "failed: " (str/join "; " failed))))
    (catch Throwable err (record! group false (errmsg err)))))

(defn- raises? [f part]
  (try (f) false
       (catch Throwable err (str/includes? (errmsg err) part))))

(defn- olist [& xs]
  (let [a (ArrayList.)]
    (doseq [x xs] (.add a x))
    a))

(defn run-condense-local []
  (let [m omap
        l olist
        json (fn [v] (s/jsonify v (omap "indent" 0)))
        nodes (fn [c] (s/size (s/getprop c "node")))
        eqv (fn [a b] (ou/deepequal (toomni a) (toomni b)))
        at (fn [view path] ((:at view) path))]

    (checks "condense-deterministic"
            (fn []
              (let [src (m "b" (m "m" "GET") "a" (m "m" "GET") "l" (l 1 "x" true))
                    reordered (m "l" (l 1 "x" true) "a" (m "m" "GET") "b" (m "m" "GET"))]
                [["the same input gives the same bytes" (= (json (s/condense src)) (json (s/condense src)))]
                 ["insertion order does not change the bytes"
                  (= (json (s/condense src)) (json (s/condense reordered)))]])))

    (checks "condense-shares-identical-subtrees"
            (fn []
              (let [one (s/condense (m "x" (m "m" "GET" "p" "/1")))
                    two (s/condense (m "x" (m "m" "GET" "p" "/1") "y" (m "m" "GET" "p" "/1")))
                    three (s/condense (m "x" (m "m" "GET") "y" (m "m" "PUT") "z" (m "m" "POST")))]
                [["a second identical subtree adds no node" (= (nodes two) (nodes one))]
                 ["distinct subtrees add nodes" (> (nodes three) (nodes two))]])))

    (checks "condense-round-trips-by-value"
            (fn []
              (let [src (m "a" (m "b" (l 1 "x" true nil (m))) "c" "z")]
                [["expand undoes condense" (eqv (s/expand (s/condense src)) src)]])))

    (checks "condense-getpath-is-transparent"
            (fn []
              (let [src (m "entity" (m "p" (m "op" (m "list" (m "method" "GET")))))
                    c (s/condense src)]
                [["a node reads as the plain one"
                  (eqv (s/getpath c (l "entity" "p" "op" "list")) (s/getpath src (l "entity" "p" "op" "list")))]
                 ["a scalar reads" (= "GET" (s/getpath c (l "entity" "p" "op" "list" "method")))]
                 ["a miss is absent" (nil? (s/getpath c (l "entity" "nope")))]])))

    (checks "condense-view-reads-without-materialising"
            (fn []
              (let [v (s/condenseview (s/condense (m "entity" (m "a" (m "v" 1) "b" (m "v" 2)) "other" 9)))]
                [["keys" (= ["a" "b"] ((:keys v) "entity"))]
                 ["at and get" (= 2 ((:get (at (at v "entity") "b")) "v"))]
                 ["has a path" (true? ((:has v) "entity.a"))]
                 ["has no path" (false? ((:has v) "entity.zz"))]
                 ["size" (= 2 ((:size v)))]])))

    (checks "condense-value-copies-and-ref-shares"
            (fn []
              (let [v (s/condenseview (s/condense (m "a" (m "m" "GET") "b" (m "m" "GET"))))
                    x ((:get v) "a")
                    y ((:get v) "b")
                    same (eqv x y)]
                (s/setprop x "m" "MUTATED")
                [["equal by value" same]
                 ["distinct nodes" (not (identical? x y))]
                 ["a copy's mutation stays in the copy" (= "GET" (s/getprop ((:get v) "b") "m"))]
                 ["ref hands out one node" (identical? ((:ref (at v "a"))) ((:ref (at v "a"))))]])))

    (checks "condense-preserves-proto-named-keys-and-values"
            (fn []
              (let [asvalue (m "x" "__proto__")]
                [["as a value" (eqv (s/expand (s/condense asvalue)) asvalue)]
                 ["as a key" (= "{\"__proto__\":1}" (json (s/expand (s/condense (m "__proto__" 1)))))]])))

    (checks "condense-getpath-matches-plain-on-null-and-options"
            (fn []
              (let [store (m "base" (m "x" 1))
                    opts (m "base" "base")]
                [["a stored null reads as the plain one"
                  (= (s/getpath (s/condense (m "a" nil)) "a") (s/getpath (m "a" nil) "a"))]
                 ["a stored null reads as absent" (nil? (s/getpath (s/condense (m "a" nil)) "a"))]
                 ["base is honoured" (= (s/getpath (s/condense store) "x" opts) (s/getpath store "x" opts))]
                 ["base reads the value" (= 1 (s/getpath (s/condense store) "x" opts))]])))

    ;; A plain list read misses each of these, and condensing must not change
    ;; which value a path selects.
    (checks "condense-list-keys-are-canonical-integers"
            (fn []
              (let [plain (m "l" (l 10 20))
                    c (s/condense plain)]
                (conj (vec (for [k ["01" "1e0" " 1" "+1" "1.0" "-0"]]
                             [(str (pr-str k) " reads as the plain one")
                              (= (s/getpath c (l "l" k)) (s/getpath plain (l "l" k)))]))
                      ["\"1\" reads" (= 20 (s/getpath c (l "l" "1")))]))))

    (checks "condense-symbols-sort-by-code-point"
            (fn []
              (let [sym (vec (s/getprop (s/condense (m "a" "𐀀" "b" "￿")) "sym"))]
                [["U+FFFF sorts before U+10000" (< (.indexOf sym "￿") (.indexOf sym "𐀀"))]])))

    (checks "condense-map-pairs-ascend-by-symbol-id"
            (fn []
              (let [c (s/condense (m "𐀀" 1 "￿" 2))]
                [["U+10000 reads" (= 1 (s/getpath c "𐀀"))]
                 ["U+FFFF reads" (= 2 (s/getpath c "￿"))]])))

    (checks "condense-invalid-key-mutations-stay-no-ops"
            (fn []
              (let [c (s/condense (m "a" 1))]
                [["delprop with no key" (identical? c (s/delprop c nil))]
                 ["setprop with no key" (identical? c (s/setprop c nil 1))]
                 ["delprop with a key raises" (raises? #(s/delprop c "sym") "immutable")]])))

    (checks "condense-is-immutable"
            (fn []
              (let [c (s/condense (m "a" 1))
                    e (s/expand c)]
                (s/setpath e "a" 2)
                [["setpath raises" (raises? #(s/setpath c "a" 2) "immutable")]
                 ["setprop raises" (raises? #(s/setprop c "a" 2) "immutable")]
                 ["delprop raises" (raises? #(s/delprop c "sym") "immutable")]
                 ["the expanded copy is mutable" (= 2 (s/getprop e "a"))]])))))

;; ---------------------------------------------------------------------------
;; validate: what the corpus shape cannot express
;; ---------------------------------------------------------------------------

(defn run-validate-local []
  (let [m omap
        l olist
        errsof (fn [data spec]
                 (let [errs (ArrayList.)]
                   (s/validate data spec (omap "errs" errs))
                   (vec errs)))]

    (checks "validate-child-one-error-per-failure"
            (fn []
              (vec (for [spec [(m "x" (m "`$CHILD`" "`$NUMBER`")) (m "x" (l "`$CHILD`" "`$NUMBER`"))]]
                     [(s/stringify spec) (= 1 (count (errsof (m "x" 1) spec)))]))))

    ;; Function values are outside the JSON corpus.
    (checks "validate-names-function-valued-key"
            (fn []
              (let [f (fn [x] x)
                    sink (m "sink" (l "`$NOF`" (m "min" 1) "`$FUNCTION`" "`$NIL`"))
                    spec (m "a" (l "`$NOF`" (m "min" 1) sink "`$NIL`"))]
                [["a function value admits" (empty? (errsof (m "sink" f) sink))]
                 ["stringify names a function" (= "<function>" (s/stringify f))]
                 ["stringify names a function-valued key"
                  (= "{a:<function>,b:1}" (s/stringify (m "b" 1 "a" f)))]
                 ["stringify names functions in a list"
                  (= "[<function>,{c:<function>}]" (s/stringify (l f (m "c" f))))]
                 ["the refusal names the key"
                  (raises? #(s/validate (m "a" (m "snk" f)) spec) "found map: {snk:<function>}")]])))

    ;; A caller's own checker for a type name counts in a trial too.
    (checks "validate-own-checker-in-a-trial"
            (fn []
              (let [even (fn [_inj _val _ref ^java.util.Map store]
                           (let [n (.get store "$TOP")]
                             (when (odd? n) (.add ^java.util.List (.get store "$ERRS") "odd"))
                             n))
                    refusal (fn [n]
                              (let [errs (ArrayList.)]
                                (s/validate n (l "`$NOF`" 1 "`$NUMBER`")
                                            (omap "extra" (omap "$NUMBER" even) "errs" errs))
                                (vec errs)))]
                [["it admits" (= [] (refusal 2))]
                 ["it refuses"
                  (= ["Expected exactly 1 of number, but found integer: 3."] (refusal 3))]])))

    ;; The corpus cannot carry 2.0, which JavaScript reads as 2.
    (checks "validate-nof-integral-decimal-count"
            (fn []
              (let [nof (fn [cnt] (l "`$NOF`" cnt "`$NUMBER`" "`$INTEGER`"))]
                [["2.0 admits" (empty? (errsof 1 (nof 2.0)))]
                 ["2.0 counts as 2"
                  (= ["Expected exactly 2 of number, integer, but found string: x."] (errsof "x" (nof 2.0)))]
                 ["min 1.0 and max 2.0 count as 1 and 2"
                  (= ["Expected 1 to 2 of number, integer, but found string: x."]
                     (errsof "x" (nof (m "min" 1.0 "max" 2.0))))]])))))

;; ---------------------------------------------------------------------------
;; Case mapping: the default locale must not reach it
;; ---------------------------------------------------------------------------

(defn run-locale-local []
  (checks "case-ignores-the-default-locale"
          (fn []
            (let [saved (Locale/getDefault)
                  l olist
                  errsof (fn [data spec]
                           (let [errs (ArrayList.)]
                             (s/validate data spec (omap "errs" errs))
                             (vec errs)))
                  cased (fn [name] (mapv #(s/transform (omap "a" %) (l "`$FORMAT`" name "`a`")) ["title" "TITLE"]))]
              (try
                (Locale/setDefault (Locale/forLanguageTag "tr-TR"))
                [["the default locale is Turkish" (= "\u0131" (str/lower-case "I"))]
                 ["an integer, a string and a list are admitted"
                  (empty? (errsof (omap "n" 1 "s" "x" "l" (l 1))
                                  (omap "n" "`$INTEGER`" "s" "`$STRING`" "l" "`$LIST`")))]
                 ["a type's name"
                  (= ["Expected integer, but found string: x."] (errsof "x" "`$INTEGER`"))]
                 ["the names of $NOF"
                  (= ["Expected exactly 1 of list, string, but found integer: 1."]
                     (errsof 1 (l "`$NOF`" 1 "`$LIST`" "`$STRING`")))]
                 ["the names of $EXACT"
                  (= ["Expected value exactly equal to list, but found integer: 1."]
                     (errsof 1 (l "`$EXACT`" "`$LIST`")))]
                 ["the name in $RANGE"
                  (= ["Expected integer, but found string: x."]
                     (errsof "x" (l "`$RANGE`" (omap "min" 1) "`$INTEGER`")))]
                 ["the name in $CONTAINS"
                  (= ["Expected a list containing at least 1 of string, but found list: [1,2]."]
                     (errsof (l 1 2) (l "`$CONTAINS`" (omap "min" 1) "`$STRING`")))]
                 ["upper" (= ["TITLE" "TITLE"] (cased "upper"))]
                 ["lower" (= ["title" "title"] (cased "lower"))]]
                (finally (Locale/setDefault saved)))))))

;; ---------------------------------------------------------------------------
;; jsonify: numbers the corpus cannot carry
;; ---------------------------------------------------------------------------

(defn run-jsonify-local []
  (checks "jsonify-number-past-a-long"
          (fn []
            (let [js #(s/jsonify % (omap "indent" 0))
                  reads-back #(= % (Double/parseDouble (js %)))]
              [["NaN is null" (= "null" (js Double/NaN))]
               ["Infinity is null" (= "null" (js Double/NEGATIVE_INFINITY))]
               ["1e15 keeps its digits" (= "1000000000000000" (js 1e15))]
               ["1e21 reads back" (reads-back 1e21)]
               ["-2^63 reads back" (reads-back -9.223372036854775808E18)]
               ["the largest double reads back" (reads-back Double/MAX_VALUE)]
               ["a list holding 1e21" (.startsWith ^String (js (olist 0.5 1e21)) "[0.5,1")]])))
  (checks "strkey-number-past-a-long"
          (fn []
            [["a long keeps its digits" (= "9007199254740993" (s/strkey 9007199254740993))]
             ["2^64 - 1" (= "18446744073709551615" (s/strkey 18446744073709551615N))]
             ["a decimal's whole part" (= "9007199254740993" (s/strkey 9007199254740993.5M))]
             ["1e19" (= "10000000000000000000" (s/strkey 1e19))]
             ["-1e19" (= "-10000000000000000000" (s/strkey -1e19))]
             ["-0.0" (= "0" (s/strkey -0.0))]
             ["NaN is no key" (= "" (s/strkey Double/NaN))]
             ["Infinity" (= "Infinity" (s/strkey Double/POSITIVE_INFINITY))]
             ["a path" (= "a.18446744073709551615.-3" (s/pathify (olist "a" 18446744073709551615N -2.5)))]
             ["the size of 1e19" (== 1e19 (s/size 1e19))]
             ["a slice below 1e19" (== 5 (s/slice 5 nil 1e19))]
             ["a slice below the smallest long" (== -9223372036854775809N (s/slice 0 nil Long/MIN_VALUE))]]))
  (checks "a-double-is-the-whole-number-it-holds"
          (fn []
            (let [ids #(count (s/select (olist (omap "id" %1)) (omap "id" %2)))
                  near #(s/select (olist (omap "id" 9007199254740992) (omap "id" 9007199254740993))
                                  (omap "id" %))]
              [["3.0 is an integer" (= (s/typify 3) (s/typify 3.0))]
               ["1e19 is an integer" (= (s/typify 3) (s/typify 1e19))]
               ["3.5 is a decimal" (not= (s/typify 3) (s/typify 3.5))]
               ["Infinity is a decimal" (= (s/typify 3.5) (s/typify Double/POSITIVE_INFINITY))]
               ["3 finds 3.0" (= 1 (ids 3.0 3))]
               ["3.0 finds 3" (= 1 (ids 3 3.0))]
               ["3.5 does not find 3" (= 0 (ids 3 3.5))]
               ["an id finds itself alone" (= [9007199254740993] (mapv #(get % "id") (near 9007199254740993)))]]))))

;; ---------------------------------------------------------------------------
;; inject: what the corpus cannot time
;; ---------------------------------------------------------------------------

(defn run-inject-local []
  (checks "inject-unclosed-backtick-is-linear"
          (fn []
            (let [big (str "`" (str/join (repeat 64000 "1")))
                  start (System/nanoTime)
                  injected (s/getprop (s/inject (omap "a" big) (omap)) "a")
                  valid (s/getprop (s/validate (omap "a" big) (omap "a" big)) "a")
                  stray (s/getprop (s/inject (omap "a" (str big "``")) (omap)) "a")
                  ms (quot (- (System/nanoTime) start) 1000000)]
              [["inject keeps it" (= big injected)]
               ["validate keeps it" (= big valid)]
               ["a stray pair resolves" (= "`" stray)]
               [(str ms "ms") (< ms 1000)]])))
  (checks "inject-full-excludes-final-newline"
          (fn []
            [["the newline stays" (= "1\n" (s/getprop (s/inject (omap "x" "`a`\n") (omap "a" 1)) "x"))]])))

;; ---------------------------------------------------------------------------
;; The client path
;; ---------------------------------------------------------------------------

;; `DEF.client`, client-scoped options, and `contextify`. This port had no such
;; test. It is the only thing that exercises subject resolution through a
;; PROVIDER rather than through a callback this file hands over - so nothing
;; here had ever checked that a corpus `client` key resolves, or that a
;; `DEF.client` entry's options reach the subject.
;;
;; The subject talks to omni DIRECTLY, in omni's own value type: the runner
;; resolves it by name off the provider, so there is no `in` to convert and no
;; result for the bridge to convert back.
(defn- check [options args]
  (let [foo (get options "foo")
        foos (if (ou/isnone foo) "" (ou/stringify foo))
        ctx (first args)
        bar (get-in ctx ["meta" "bar"])
        bars (if (ou/isnone bar) "0" (ou/stringify bar))]
    (array-map "zed" (str "ZED" foos "_" bars))))

(defn- client-provider [options]
  {:subject (fn [name] (when (= "check" name) (fn [args] (check options args))))
   ;; A DEF.client entry becomes another provider, carrying its options.
   :client client-provider
   ;; This port adds nothing to a context; the hook must exist so omni
   ;; installs `client` on it.
   :contextify identity})

(defn run-client [testfile]
  (try
    (let [runner (omni/make-runner testfile (client-provider (array-map)))
          runpack (runner "check")]
      ;; No subject: the runner resolves it by name off the provider, which is
      ;; the whole point of the group.
      ((:runsetflags runpack) ((:set runpack) "basic") {:null true :name "check.basic"} nil)
      (record! "check.basic" true nil))
    (catch Throwable err (record! "check.basic" false (errmsg err)))))

;; ---------------------------------------------------------------------------
;; main
;; ---------------------------------------------------------------------------

(defn -main [& args]
  (let [testfile (or (first args) "../build/test/test.json")
        runner (omni/make-runner testfile)
        runpack (runner "struct")]
    (binding [*results* (atom {:pass [] :fail []})]
      (run-all runpack (tostruct (:spec runpack)))
      (run-condense-local)
      (run-validate-local)
      (run-locale-local)
      (run-jsonify-local)
      (run-inject-local)
      (run-client testfile)
      (let [r @*results*
            np (count (:pass r))
            nf (count (:fail r))]
        (doseq [f (:fail r)]
          (println "FAIL" (:group f) "-" (:msg f)))
        (println)
        (println (str (+ np nf) " groups, " nf " failed"))
        (when (pos? nf) (System/exit 1))))))
