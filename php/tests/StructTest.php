<?php

require_once __DIR__ . '/../src/Struct.php';
require_once __DIR__ . '/omni.php';
require_once __DIR__ . '/SDK.php';

use PHPUnit\Framework\TestCase;
use Voxgig\Struct\Struct;
use Voxgig\Struct\ListRef;
use Voxgig\Struct\Runner;
use Voxgig\Struct\SDK;

/**
 * The corpus is driven by voxgig/omni, via its struct compat shim - see
 * tests/omni.php. Before this, these tests hand-rolled their own loop over
 * `$tests->set`, which understood `in`, `args`, `err` and `out` and nothing
 * else: no `ctx`, no `match`, no `client`, no NULL/UNDEF marks, no `null`
 * flag. Groups needing any of those simply had no test method, so **350 of
 * 1395 corpus entries never ran here**.
 *
 * The group list and per-group flags below mirror javascript/test/struct.test.js,
 * which is the reference usage of this corpus.
 */
class StructTest extends TestCase
{
    private const CORPUS = '../../build/test/test.json';

    /** @var array{spec:mixed,runset:callable,runsetflags:callable,subject:mixed,client:mixed} */
    private array $pack;

    /** The `struct` subtree, navigable as `$this->testSpec->minor->isnode`. */
    private stdClass|array $testSpec;

    protected function setUp(): void
    {
        $runner = Runner::makeRunner(self::CORPUS, SDK::test());
        $this->pack = $runner('struct');
        $this->testSpec = self::specview($this->pack['spec']);
    }

    /**
     * omni hands back the spec as nested arrays. The test methods below read
     * it as `$this->testSpec->minor->isnode`, so intermediate levels become
     * objects - but a GROUP node (the thing carrying `set`) is left as the
     * array omni's runner expects to be handed back.
     */
    private static function specview(mixed $node): mixed
    {
        if (!is_array($node)) {
            return $node;
        }
        // A GROUP node is one carrying a NON-EMPTY `set`. The intermediate
        // levels (`struct.minor`, `struct.validate`, ...) each carry an empty
        // `set` of their own, so testing for the key alone stops the walk one
        // level too high and the group nodes never become reachable.
        if (isset($node['set']) && is_array($node['set']) && [] !== $node['set']) {
            return $node;
        }
        // A LIST stays a list. Only maps become objects - turning `[a, b]` into
        // an object with keys 0 and 1 stops it being a list, and anything the
        // bespoke tests then hand to `merge`/`walk` is no longer what the
        // corpus authored.
        if (array_is_list($node)) {
            return array_map([self::class, 'specview'], $node);
        }
        $out = new stdClass();
        foreach ($node as $key => $val) {
            $out->{$key} = self::specview($val);
        }
        return $out;
    }

    /**
     * Run one corpus group through omni.
     *
     * `$flags` was a `bool $forceEquals` before the swap - omni always deep
     * equals, so a bool is accepted and ignored rather than editing every
     * call site to drop it.
     */
    private function testSet(mixed $tests, callable $apply, array|bool $flags = []): void
    {
        $this->assertIsArray($tests, 'corpus group missing or not a group node');
        $useflags = is_array($flags) ? $flags : [];

        try {
            ($this->pack['runsetflags'])($tests, $useflags, $apply);
        } catch (\Throwable $err) {
            // omni raises with the entry, the expectation and what it got.
            $this->fail($err->getMessage());
        }

        // Reaching here means every entry in the group matched.
        $this->assertTrue(true);
    }


    /**
     * Compare on a common representation: map values may be a stdClass or an
     * associative array depending on which side produced them. Used only by
     * the bespoke tests below - corpus groups go through omni, which does its
     * own deep equality.
     */
    private static function normalizeMaps(mixed $val, int $depth = 0): mixed
    {
        if ($depth > 64) {
            return $val;
        }
        if ($val instanceof \stdClass) {
            $out = [];
            foreach (get_object_vars($val) as $k => $v) {
                $out[$k] = self::normalizeMaps($v, $depth + 1);
            }
            return $out;
        }
        if ($val instanceof ListRef) {
            $val = $val->list;
        }
        if (is_array($val)) {
            $out = [];
            foreach ($val as $k => $v) {
                $out[$k] = self::normalizeMaps($v, $depth + 1);
            }
            return $out;
        }
        return $val;
    }

    /** Read a field from an entry's `in`, which may be a map or an object. */
    private static function vin(mixed $v, string $key, mixed $alt = null): mixed
    {
        if (is_array($v)) {
            return array_key_exists($key, $v) ? $v[$key] : $alt;
        }
        if (is_object($v)) {
            return property_exists($v, $key) ? $v->{$key} : $alt;
        }
        return $alt;
    }

    public function testExists(): void
    {
        $this->assertEquals('string', gettype([Struct::class, 'clone'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'delprop'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'escre'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'escurl'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'getelem'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'getprop'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'getpath'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'haskey'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'inject'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'isempty'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'isfunc'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'iskey'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'islist'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'ismap'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'isnode'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'items'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'joinurl'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'jsonify'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'keysof'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'merge'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'pad'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'pathify'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'select'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'size'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'slice'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'setprop'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'strkey'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'stringify'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'transform'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'typify'][0]));
        $this->assertEquals('string', gettype([Struct::class, 'validate'][0]));

        $this->assertEquals('string', gettype([Struct::class, 'walk'][0]));
    }

    // ——— Condense ———

    public function testCondenseCondense(): void
    {
        $this->testSet($this->testSpec->condense->condense, [Struct::class, 'condense'], ['null' => false]);
    }

    public function testCondenseExpand(): void
    {
        $this->testSet($this->testSpec->condense->expand, [Struct::class, 'expand'], ['null' => false]);
    }

    public function testCondenseIscondensed(): void
    {
        $this->testSet($this->testSpec->condense->iscondensed, [Struct::class, 'iscondensed'], ['null' => false]);
    }

    // What the corpus shape cannot express: identity, sharing, laziness and
    // the immutability contract.

    public function testCondenseDeterministic(): void
    {
        $src = json_decode('{"b":{"m":"GET"},"a":{"m":"GET"},"l":[1,"x",true]}');
        $this->assertSame(json_encode(Struct::condense($src)), json_encode(Struct::condense($src)));
        // Keys are stored by symbol id, so insertion order does not change the bytes.
        $reordered = json_decode('{"l":[1,"x",true],"a":{"m":"GET"},"b":{"m":"GET"}}');
        $this->assertSame(json_encode(Struct::condense($src)), json_encode(Struct::condense($reordered)));
    }

    public function testCondenseSharesIdenticalSubtrees(): void
    {
        $one = Struct::condense(json_decode('{"x":{"m":"GET","p":"/1"}}'));
        $two = Struct::condense(json_decode('{"x":{"m":"GET","p":"/1"},"y":{"m":"GET","p":"/1"}}'));
        $this->assertCount(count($one->node), $two->node);
        $three = Struct::condense(json_decode('{"x":{"m":"GET"},"y":{"m":"PUT"},"z":{"m":"POST"}}'));
        $this->assertGreaterThan(count($two->node), count($three->node));
    }

    public function testCondenseRoundTripsByValue(): void
    {
        $json = '{"a":{"b":[1,"x",true,null,{}]},"c":"z"}';
        $this->assertSame($json, json_encode(Struct::expand(Struct::condense(json_decode($json)))));
    }

    public function testCondenseGetpathIsTransparent(): void
    {
        $src = json_decode('{"entity":{"p":{"op":{"list":{"method":"GET"}}}}}');
        $c = Struct::condense($src);
        $this->assertEquals(
            Struct::getpath($src, ['entity', 'p', 'op', 'list']),
            Struct::getpath($c, ['entity', 'p', 'op', 'list'])
        );
        $this->assertSame('GET', Struct::getpath($c, ['entity', 'p', 'op', 'list', 'method']));
        $this->assertSame(Struct::undef(), Struct::getpath($c, ['entity', 'nope']));
    }

    public function testCondenseViewReadsWithoutMaterialising(): void
    {
        $v = Struct::condenseview(Struct::condense(json_decode('{"entity":{"a":{"v":1},"b":{"v":2}},"other":9}')));
        $this->assertSame(['a', 'b'], $v->keys('entity'));
        $this->assertSame(2, $v->at('entity')->at('b')->get('v'));
        $this->assertTrue($v->has('entity.a'));
        $this->assertFalse($v->has('entity.zz'));
        $this->assertSame(2, $v->size());
        $this->assertSame(['0', '1'], Struct::condenseview(Struct::condense([7, 8]))->keys());
        $this->assertFalse($v->at('entity.zz')->exists());
        $this->assertSame(0, $v->at('entity.zz')->size());
        $this->assertSame([], $v->keys('other'));
    }

    public function testCondenseValueCopiesAndRefShares(): void
    {
        $v = Struct::condenseview(Struct::condense(json_decode('{"a":{"m":"GET"},"b":{"m":"GET"}}')));
        // a and b share one node, which get() must not make observable.
        $x = $v->get('a');
        $y = $v->get('b');
        $this->assertEquals($x, $y);
        $this->assertNotSame($x, $y);
        $x->m = 'MUTATED';
        $this->assertSame('GET', $v->get('b')->m);
        $this->assertNotSame($v->at('a')->value(), $v->at('a')->value());
        // ref() is the opt-in shared materialisation.
        $this->assertSame($v->at('a')->ref(), $v->at('a')->ref());
    }

    public function testCondensePreservesProtoNamedKeysAndValues(): void
    {
        $this->assertSame('{"x":"__proto__"}', json_encode(Struct::expand(Struct::condense(json_decode('{"x":"__proto__"}')))));
        $this->assertSame('{"__proto__":1}', json_encode(Struct::expand(Struct::condense(json_decode('{"__proto__":1}')))));
    }

    public function testCondenseGetpathMatchesPlainOnNullAndOptions(): void
    {
        // Group A: a stored null reads as no value either way.
        $this->assertSame(Struct::undef(), Struct::getpath(Struct::condense(json_decode('{"a":null}')), 'a'));
        $this->assertNull(Struct::getdef(Struct::getpath(json_decode('{"a":null}'), 'a'), null));
        // A view reads the stored null as it is.
        $this->assertNull(Struct::condenseview(Struct::condense(json_decode('{"a":null}')))->get('a'));
        // A base is honoured, not skipped by the condensed read.
        $store = json_decode('{"base":{"x":1}}');
        $this->assertSame(
            Struct::getpath($store, 'x', ['base' => 'base']),
            Struct::getpath(Struct::condense($store), 'x', ['base' => 'base'])
        );
        $this->assertSame(1, Struct::getpath(Struct::condense($store), 'x', ['base' => 'base']));
    }

    public function testCondenseListKeysAreCanonicalIntegers(): void
    {
        $plain = json_decode('{"l":[10,20]}');
        $c = Struct::condense($plain);
        foreach (['01', '1e0', ' 1', '+1', '1.0', '-0', "1\n"] as $k) {
            $this->assertSame(Struct::getpath($plain, ['l', $k]), Struct::getpath($c, ['l', $k]), 'list key ' . $k);
        }
        $this->assertSame(20, Struct::getpath($c, ['l', '1']));
        $this->assertSame(20, Struct::getpath($c, ['l', 1]));
    }

    public function testCondenseSymbolsSortByCodePoint(): void
    {
        $sym = Struct::condense((object) ['a' => "\u{10000}", 'b' => "\u{FFFF}"])->sym;
        $this->assertLessThan(array_search("\u{10000}", $sym, true), array_search("\u{FFFF}", $sym, true));
    }

    public function testCondenseAstralKeysResolve(): void
    {
        // Code-unit order would put the astral key first; the stored pairs must not.
        $c = Struct::condense((object) ["\u{FF21}" => 1, "\u{1F600}" => 2]);
        $this->assertSame(2, Struct::getpath($c, ["\u{1F600}"]));
        $this->assertSame(1, Struct::getpath($c, ["\u{FF21}"]));
        $this->assertSame(2, Struct::condenseview($c)->get("\u{1F600}"));
    }

    public function testCondenseNumbersInternByValue(): void
    {
        $c = Struct::condense([1, 1.0, 2]);
        $this->assertSame('[[3,1],[3,2],[1,0,0,1]]', json_encode($c->node));
    }

    public function testCondenseInvalidKeyMutationsStayNoOps(): void
    {
        // An invalid key is ignored, so a call that cannot write does not raise.
        $c = Struct::condense((object) ['a' => 1]);
        $this->assertSame($c, Struct::delprop($c, null));
        $this->assertSame($c, Struct::setprop($c, null, 1));
        $this->assertSame($c, Struct::setprop($c, '', 1));
        // A call that could write still raises.
        $this->expectExceptionMessage('immutable');
        Struct::delprop($c, 'sym');
    }

    public function testCondenseIsImmutable(): void
    {
        $c = Struct::condense((object) ['a' => 1]);
        $raises = function (callable $fn): string {
            try {
                $fn();
            } catch (\Exception $err) {
                return $err->getMessage();
            }
            return '';
        };
        $this->assertStringContainsString('immutable', $raises(fn() => Struct::setpath($c, 'a', 2)));
        $this->assertStringContainsString('immutable', $raises(fn() => Struct::setprop($c, 'a', 2)));
        $this->assertStringContainsString('immutable', $raises(fn() => Struct::delprop($c, 'sym')));
        // The expanded copy is ordinary and mutable.
        $e = Struct::expand($c);
        Struct::setpath($e, 'a', 2);
        $this->assertSame(2, $e->a);
    }

    // ——— Minor/simple tests ———
    public function testIsnode()
    {
        $this->testSet($this->testSpec->minor->isnode, [Struct::class, 'isnode']);
    }
    public function testIsmap()
    {
        $this->testSet($this->testSpec->minor->ismap, [Struct::class, 'ismap']);
    }
    public function testIslist()
    {
        $this->testSet($this->testSpec->minor->islist, [Struct::class, 'islist']);
    }
    public function testIskey()
    {
        $this->testSet(
            $this->testSpec->minor->iskey,
            [Struct::class, 'iskey'],
            ['null' => false]
        );
    }
    public function testIsempty()
    {
        $this->testSet(
            $this->testSpec->minor->isempty,
            [Struct::class, 'isempty'],
            ['null' => false]
        );
    }
    public function testIsfunc()
    {
        $this->testSet($this->testSpec->minor->isfunc, [Struct::class, 'isfunc']);
    }
    public function testTypify()
    {
        $this->testSet(
            $this->testSpec->minor->typify,
            [Struct::class, 'typify'],
            ['null' => false]
        );
    }

    // ——— getprop needs to extract stdClass props ———
    public function testGetprop(): void
    {
        $this->testSet(
            $this->testSpec->minor->getprop,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                $alt = self::vin($input, 'alt', Struct::undef());
                return Struct::getprop($val, $key, $alt);
            },
            ['null' => false]
        );
    }

    public function testGetelem(): void
    {
        $this->testSet(
            $this->testSpec->minor->getelem,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                $alt = self::vin($input, 'alt', Struct::undef());
                return $alt === Struct::undef() ?
                    Struct::getelem($val, $key) :
                    Struct::getelem($val, $key, $alt);
            },
            ['null' => false]
        );
    }

    // ——— Simple again ———
    public function testStrkey()
    {
        $this->testSet(
            $this->testSpec->minor->strkey,
            [Struct::class, 'strkey'],
            ['null' => false]
        );
    }
    public function testHaskey()
    {
        $this->testSet(
            $this->testSpec->minor->haskey,
            function ($input) {
                $src = self::vin($input, 'src', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                return Struct::haskey($src, $key);
            },
            ['null' => false]
        );
    }

    public function testKeysof()
    {
        $this->testSet($this->testSpec->minor->keysof, [Struct::class, 'keysof']);
    }

    // ——— items returns array of [key, stdClass/array], so deep-equal ———
    public function testItems(): void
    {
        $this->testSet(
            $this->testSpec->minor->items,
            fn($in) => Struct::items($in),
            /*forceEquals=*/ true
        );
    }

    public function testEscre()
    {
        $this->testSet($this->testSpec->minor->escre, [Struct::class, 'escre']);
    }
    public function testEscurl()
    {
        $this->testSet($this->testSpec->minor->escurl, [Struct::class, 'escurl']);
    }

    public function testDelprop()
    {
        $this->testSet(
            $this->testSpec->minor->delprop,
            function ($input) {
                $parent = self::vin($input, 'parent', Struct::undef());
                $key = self::vin($input, 'key', null);
                return Struct::delprop($parent, $key);
            },
            true
        );
    }
    public function testJoinurl()
    {
        $this->testSet(
            $this->testSpec->minor->join,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $sep = self::vin($input, 'sep', null);
                $url = (self::vin($input, 'url', Struct::undef()) !== Struct::undef()) ? self::vin($input, 'url') : false;
                return Struct::join($val, $sep, $url);
            },
            ['null' => false]
        );
    }

    public function testJsonify()
    {
        $this->testSet(
            $this->testSpec->minor->jsonify,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $flags = self::vin($input, 'flags', null);
                return Struct::jsonify($val, $flags);
            },
            ['null' => false]
        );
    }

    public function testSize()
    {
        $this->testSet(
            $this->testSpec->minor->size,
            [Struct::class, 'size'],
            ['null' => false]
        );
    }

    public function testSlice()
    {
        $this->testSet(
            $this->testSpec->minor->slice,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $start = self::vin($input, 'start', null);
                $end = self::vin($input, 'end', null);
                return Struct::slice($val, $start, $end);
            },
            ['null' => false]
        );
    }

    public function testPad()
    {
        $this->testSet(
            $this->testSpec->minor->pad,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $pad = self::vin($input, 'pad', null);
                $char = self::vin($input, 'char', null);
                return Struct::pad($val, $pad, $char);
            },
            ['null' => false]
        );
    }

    // ——— stringify returns strings but built from objects, so deep-equal ———
    public function testStringify(): void
    {
        $this->testSet(
            $this->testSpec->minor->stringify,
            fn($vin) => Struct::stringify(
                Runner::NULLMARK === self::vin($vin, 'val', Struct::undef())
                    ? 'null'
                    : self::vin($vin, 'val', Struct::undef()),
                self::vin($vin, 'max')
            )
        );
    }

    // ——— pathify returns strings but tests include null-marker tweaks ———
    public function testPathify(): void
    {
        $this->testSet(
            $this->testSpec->minor->pathify,
            function ($vin) {
                $raw = self::vin($vin, 'path', Struct::undef());
                $path = Runner::NULLMARK === $raw ? Struct::undef() : $raw;
                $pathstr = str_replace('__NULL__.', '', Struct::pathify($path, self::vin($vin, 'from')));
                if (Runner::NULLMARK === $raw) {
                    $pathstr = str_replace('>', ':null>', $pathstr);
                }
                return $pathstr;
            },
            ['null' => true]
        );
    }

    // ——— sentinels: Group A null-unification and stringify(null) ———
    // regex (parity floor: Go stdlib regexp — see design/REGEX_API.md)
    public function testRegexTest(): void
    {
        $this->testSet(
            $this->testSpec->regex->test,
            function ($input) {
                return Struct::re_test(self::vin($input, 'pattern'), self::vin($input, 'input'));
            }
        );
    }

    public function testRegexFind(): void
    {
        $this->testSet(
            $this->testSpec->regex->find,
            function ($input) {
                $m = Struct::re_find(self::vin($input, 'pattern'), self::vin($input, 'input'));
                return $m === null ? null : $m;
            }
        );
    }

    public function testRegexFindAll(): void
    {
        $this->testSet(
            $this->testSpec->regex->find_all,
            function ($input) {
                return Struct::re_find_all(self::vin($input, 'pattern'), self::vin($input, 'input'));
            }
        );
    }

    public function testRegexReplace(): void
    {
        $this->testSet(
            $this->testSpec->regex->replace,
            function ($input) {
                return Struct::re_replace(self::vin($input, 'pattern'), self::vin($input, 'input'), self::vin($input, 'replacement'));
            }
        );
    }

    public function testRegexEscape(): void
    {
        $this->testSet(
            $this->testSpec->regex->escape,
            function ($input) {
                return Struct::re_escape(self::vin($input, 'val'));
            }
        );
    }

    // Mirrors perl/t/struct.t sentinels dispatch. These groups exercise the
    // canonical absent-vs-null rule: a stored JSON null counts as "no value"
    // for getprop/getelem/haskey/isempty/isnode, while stringify renders it.
    public function testSentinelsGetpropUnify(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->getprop_unify,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                $alt = self::vin($input, 'alt', Struct::undef());
                return Struct::getprop($val, $key, $alt);
            },
            ['null' => false]
        );
    }

    public function testSentinelsGetelemAbsent(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->getelem_absent,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                $alt = self::vin($input, 'alt', Struct::undef());
                return $alt === Struct::undef()
                    ? Struct::getelem($val, $key)
                    : Struct::getelem($val, $key, $alt);
            },
            ['null' => false]
        );
    }

    public function testSentinelsHaskeyUnify(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->haskey_unify,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $key = self::vin($input, 'key', Struct::undef());
                return Struct::haskey($val, $key);
            },
            ['null' => false]
        );
    }

    public function testSentinelsIsemptyUnify(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->isempty_unify,
            fn($in) => Struct::isempty($in),
            ['null' => false]
        );
    }

    public function testSentinelsIsnodeUnify(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->isnode_unify,
            fn($in) => Struct::isnode($in),
            ['null' => false]
        );
    }

    public function testSentinelsStringifyNull(): void
    {
        $this->testSet(
            $this->testSpec->sentinels->stringify_null,
            fn($in) => Struct::stringify($in),
            ['null' => false]
        );
    }

    public function testGetpropEdge(): void
    {
        // Test string array access
        $strarr = ['a', 'b', 'c', 'd', 'e'];
        $this->assertEquals('c', Struct::getprop($strarr, 2));
        $this->assertEquals('c', Struct::getprop($strarr, '2'));

        // Test integer array access
        $intarr = [2, 3, 5, 7, 11];
        $this->assertEquals(5, Struct::getprop($intarr, 2));
        $this->assertEquals(5, Struct::getprop($intarr, '2'));
    }

    public function testDelpropEdge(): void
    {
        // Test string array deletion
        $strarr0 = ['a', 'b', 'c', 'd', 'e'];
        $strarr1 = ['a', 'b', 'c', 'd', 'e'];
        $this->assertEquals(['a', 'b', 'd', 'e'], Struct::delprop($strarr0, 2));
        $this->assertEquals(['a', 'b', 'd', 'e'], Struct::delprop($strarr1, '2'));

        // Test integer array deletion
        $intarr0 = [2, 3, 5, 7, 11];
        $intarr1 = [2, 3, 5, 7, 11];
        $this->assertEquals([2, 3, 7, 11], Struct::delprop($intarr0, 2));
        $this->assertEquals([2, 3, 7, 11], Struct::delprop($intarr1, '2'));
    }

    public function testGetpathHandler(): void
    {
        $this->testSet(
            $this->testSpec->getpath->handler,
            function ($input) {
                $store = [
                    '$TOP' => self::vin($input, 'store'),
                    '$FOO' => function () {
                        return 'foo';
                    }
                ];
                $state = new \stdClass();
                $state->handler = function ($inj, $val, $cur, $ref) {
                    return $val();
                };
                return Struct::getpath(
                    $store,
                    self::vin($input, 'path'),
                    $state
                );
            }
        );
    }

    public function testClone(): void
    {
        $this->testSet(
            $this->testSpec->minor->clone,
            fn($in) => Struct::clone($in),
            ['null' => false]
        );
    }

    public function testSetprop(): void
    {
        $this->testSet(
            $this->testSpec->minor->setprop,
            function ($input) {
                $parent = self::vin($input, 'parent', Struct::undef());
                $key = self::vin($input, 'key', null);
                $val = self::vin($input, 'val', Struct::undef());
                return Struct::setprop($parent, $key, $val);
            },
            true
        );
    }

    public function testSetpropEdge(): void
    {
        // Test string array modification
        $strarr0 = ['a', 'b', 'c', 'd', 'e'];
        $strarr1 = ['a', 'b', 'c', 'd', 'e'];
        $this->assertEquals(['a', 'b', 'C', 'd', 'e'], Struct::setprop($strarr0, 2, 'C'));
        $this->assertEquals(['a', 'b', 'CC', 'd', 'e'], Struct::setprop($strarr1, '2', 'CC'));

        // Test integer array modification
        $intarr0 = [2, 3, 5, 7, 11];
        $intarr1 = [2, 3, 5, 7, 11];
        $this->assertEquals([2, 3, 55, 7, 11], Struct::setprop($intarr0, 2, 55));
        $this->assertEquals([2, 3, 555, 7, 11], Struct::setprop($intarr1, '2', 555));
    }

    public function testMergeLongList(): void
    {
        $list = array_map(fn($i) => 'item' . $i, range(1, 32000));
        $t0 = hrtime(true);
        $out = Struct::merge([[], ['body' => $list]]);
        $seconds = (hrtime(true) - $t0) / 1e9;

        $this->assertSame($list, $out->body);
        // A merge quadratic in list length takes many times this bound.
        $this->assertLessThan(2.0, $seconds);
    }

    public function testUndefPlaceholderStaysEmpty(): void
    {
        $placeholder = Struct::undef();
        Struct::setprop($placeholder, 'x', 1);
        $orphan = Struct::setpath(Struct::undef(), 'a.b', 1);
        Struct::select([['a' => 1]], Struct::undef());

        $this->assertEquals((object) ['b' => 1], $orphan);
        $missing = Struct::getpath([], 'other.path');
        $this->assertSame(Struct::undef(), $missing);
        $this->assertSame([], get_object_vars($missing));
    }

    /**
     * A map key of decimal digits goes first; any other key goes last. The
     * digit test is ctype_digit's, without the ctype extension.
     */
    public function testSetpropDigitKeysWithoutCtype(): void
    {
        $isdigits = new \ReflectionMethod(Struct::class, '_isdigits');
        $ctype = function_exists('ctype_digit');

        $cases = [
            ['', false], ['0', true], ['007', true], ["12\n", false], ['-1', false],
            ['1.5', false], [' 1', false], ['١', false],
            [0, true], [7, true], [-1, false],
        ];
        foreach ($cases as [$key, $digits]) {
            $label = var_export($key, true);
            $this->assertSame($digits, $isdigits->invoke(null, (string) $key), $label);
            if ($ctype) {
                $this->assertSame(ctype_digit((string) $key), $digits, 'ctype_digit ' . $label);
            }

            $parent = ['a' => 1];
            Struct::setprop($parent, $key, 'x');
            $expect = match (true) {
                '' === $key => ['a' => 1],
                $digits => [$key => 'x', 'a' => 1],
                default => ['a' => 1, $key => 'x'],
            };
            $this->assertSame($expect, $parent, 'setprop ' . $label);
        }

        if ($ctype) {
            for ($b = 0; $b < 256; $b++) {
                foreach ([chr($b), '1' . chr($b) . '2'] as $s) {
                    $this->assertSame(ctype_digit($s), $isdigits->invoke(null, $s), 'byte ' . $b);
                }
            }
        }
    }

    public function testWalkLog(): void
    {
        $spec = $this->testSpec->walk->log;
        $test = Struct::clone($spec);

        $log = [];
        $walklog = function ($key, $val, $parent, $path) use (&$log) {
            $kstr = ($key === null) ? '' : Struct::stringify($key);
            $pstr = ($parent === null) ? '' : Struct::stringify($parent);
            $log[] = 'k=' . $kstr
                . ', v=' . Struct::stringify($val)
                . ', p=' . $pstr
                . ', t=' . Struct::pathify($path);
            return $val;
        };

        Struct::walk($test->in, null, $walklog);
        $this->assertEquals(
            $test->out->after,
            $log,
            "walk-log after did not match"
        );

        $log = [];
        Struct::walk($test->in, $walklog);
        $this->assertEquals(
            $test->out->before,
            $log,
            "walk-log before did not match"
        );

        $log = [];
        Struct::walk($test->in, $walklog, $walklog);
        $this->assertEquals(
            $test->out->both,
            $log,
            "walk-log both did not match"
        );
    }

    /**
     * @covers \Voxgig\Struct\Struct::walk
     */
    public function testWalkBasic(): void
    {
        $this->testSet(
            $this->testSpec->walk->basic,
            function ($input) {
                return Struct::walk(
                    $input,
                    function ($_k, $v, $_p, $path) {
                        return is_string($v)
                            ? $v . '~' . implode('.', $path)
                            : $v;
                    }
                );
            },
            true
        );
    }


    public function testMergeBasic(): void
    {
        $spec = $this->testSpec->merge->basic;
        $in = Struct::clone($spec->in);
        $out = Struct::merge($in);

        $this->assertEquals(
            $spec->out,
            $out,
            "merge-basic did not produce the expected result"
        );
    }

    public function testMergeCases(): void
    {
        $this->testSet(
            $this->testSpec->merge->cases,
            // take the input array/val as-is, don't try to read ->in again
            fn($in) => Struct::merge($in),
            /* force deep‐equal */ true
        );
    }

    public function testMergeArray(): void
    {
        $this->testSet(
            $this->testSpec->merge->array,
            fn($in) => Struct::merge($in),
            /* force deep‐equal */ true
        );
    }

    public function testMergeIntegrity(): void
    {
        $this->testSet(
            $this->testSpec->merge->integrity,
            fn($in) => Struct::merge($in),
            /* force deep‐equal */ true
        );
    }

    public function testMergeSpecial(): void
    {
        // Function‐value merging
        $f0 = function () {
            return null;
        };

        // single‐element list → that element
        $this->assertSame($f0, Struct::merge([$f0]));

        // null then f0 → f0 wins
        $this->assertSame($f0, Struct::merge([null, $f0]));

        // map with function property
        $obj1 = new stdClass();
        $obj1->a = $f0;
        $this->assertEquals(
            $obj1,
            Struct::merge([$obj1])
        );

        // nested map
        $obj2 = new stdClass();
        $obj2->a = new stdClass();
        $obj2->a->b = $f0;
        $this->assertEquals(
            $obj2,
            Struct::merge([$obj2])
        );

        // A later element keeps its own nodes. The corpus runner passes
        // arrays, which are copies, so it cannot see a stdClass change.
        $over = (object)['a' => (object)['c' => 25, 'n' => null]];
        $out = Struct::merge([(object)['a' => (object)['b' => 14]], $over]);
        $this->assertEquals((object)['a' => (object)['b' => 14, 'c' => 25, 'n' => null]], $out);
        $this->assertEquals((object)['a' => (object)['c' => 25, 'n' => null]], $over);
        $this->assertNotSame($over->a, $out->a);
    }

    public function testGetpathBasic(): void
    {
        $this->testSet(
            $this->testSpec->getpath->basic,
            function ($input) {
                $path = self::vin($input, 'path', Struct::undef());
                $store = self::vin($input, 'store', Struct::undef());
                $result = Struct::getpath($store, $path);
                return $result;
            },
            true
        );
    }

    public function testGetpathRelative(): void
    {
        $this->testSet(
            $this->testSpec->getpath->relative,
            function ($input) {
                $path = self::vin($input, 'path', Struct::undef());
                $store = self::vin($input, 'store', Struct::undef());
                $state = new \stdClass();
                if ((self::vin($input, 'dparent', Struct::undef()) !== Struct::undef())) {
                    $state->dparent = self::vin($input, 'dparent');
                }
                if ((self::vin($input, 'dpath', Struct::undef()) !== Struct::undef())) {
                    $state->dpath = explode('.', self::vin($input, 'dpath'));
                }
                $result = Struct::getpath($store, $path, $state);
                return $result;
            },
            true
        );
    }

    public function testGetpathSpecial(): void
    {
        $this->testSet(
            $this->testSpec->getpath->special,
            function ($input) {
                $path = self::vin($input, 'path', Struct::undef());
                $store = self::vin($input, 'store', Struct::undef());
                $state = self::vin($input, 'inj', null);
                $result = Struct::getpath($store, $path, $state);
                return $result;
            },
            true
        );
    }

    public function testInjectBasic(): void
    {
        // single‐case spec: injectSpec.basic
        $spec = $this->testSpec->inject->basic;
        // clone the input so we don't modify the fixture
        $val = Struct::clone($spec->in->val);
        $store = $spec->in->store;

        $result = Struct::inject($val, $store);

        $this->assertEquals(
            $spec->out,
            $result,
            "inject-basic did not produce the expected result"
        );
    }

    public function testInjectString(): void
    {
        $this->testSet(
            $this->testSpec->inject->string,
            fn($vin) => Struct::inject(
                self::vin($vin, 'val'),
                self::vin($vin, 'store'),
                (object) ['modify' => [Runner::class, 'nullModifier']]
            )
        );
    }

    /**
     * @suppressWarnings(PHPMD.UnusedLocalVariable)
     * @suppressWarnings(PHPMD.UnusedFormalParameter)
     */
    public function testInjectDeep(): void
    {
        $this->testSet(
            $this->testSpec->inject->deep,
            function ($in) {
                // deep tests never need a modifier or current
                $val = self::vin($in, 'val', null);
                $store = self::vin($in, 'store', null);
                return Struct::inject($val, $store);
            },
            /* force deep‐equal */ true
        );
    }

    public function testInjectUnclosedBacktickIsLinear(): void
    {
        $s = '`' . str_repeat('1', 64000);
        $start = microtime(true);
        $this->assertSame($s, Struct::inject((object) ['a' => $s], (object) [])->a);
        $this->assertSame($s, Struct::getprop(Struct::validate((object) ['a' => $s], (object) ['a' => $s]), 'a'));
        $this->assertSame('`', Struct::inject((object) ['a' => $s . '``'], (object) [])->a);
        $ms = (microtime(true) - $start) * 1000;
        $this->assertLessThan(1000, $ms, round($ms) . 'ms');
    }

    public function testInjectFullExcludesFinalNewline(): void
    {
        $this->assertSame("1\n", Struct::inject((object) ['x' => "`a`\n"], (object) ['a' => 1])->x);
    }

    // ——— transform-basic ———
    public function testTransformBasic(): void
    {
        // single‐case test (no "set" array)
        $test = $this->testSpec->transform->basic;
        $in = $test->in;
        $out = Struct::transform(self::vin($in, 'data'), self::vin($in, 'spec'));
        $this->assertEquals(
            self::normalizeMaps($test->out),
            self::normalizeMaps($out),
            'transform-basic failed'
        );
    }

    // ——— transform-paths ———
    public function testTransformPaths(): void
    {
        $this->testSet(
            $this->testSpec->transform->paths,
            fn($vin) => Struct::transform(
                self::vin($vin, 'data', Struct::undef()),
                self::vin($vin, 'spec', null)
            )
        );
    }

    // ——— transform-cmds ———
    public function testTransformCmds(): void
    {
        $this->testSet(
            $this->testSpec->transform->cmds,
            fn($vin) => Struct::transform(
                self::vin($vin, 'data', Struct::undef()),
                self::vin($vin, 'spec', null)
            )
        );
    }

    // ——— transform-each ———
    public function testTransformEach(): void
    {
        $this->testSet(
            $this->testSpec->transform->each,
            fn($vin) => Struct::transform(self::vin($vin, 'data'), self::vin($vin, 'spec'))
        );
    }

    public function testTransformPack(): void
    {
        $this->testSet(
            $this->testSpec->transform->pack,
            fn($vin) => Struct::transform(self::vin($vin, 'data'), self::vin($vin, 'spec'))
        );
    }

    public function testTransformModify(): void
    {
        $this->testSet(
            $this->testSpec->transform->modify,
            function ($vin) {
                $opts = new \stdClass();
                $opts->extra = self::vin($vin, 'store', Struct::undef());
                $opts->modify = function ($val, $key, $parent) {
                    if ($key !== null && $parent !== null && is_string($val)) {
                        Struct::setprop($parent, $key, '@' . $val);
                    }
                };
                return Struct::transform(
                    self::vin($vin, 'data'),
                    self::vin($vin, 'spec'),
                    $opts
                );
            }
        );
    }

    public function testTransformRef(): void
    {
        $this->testSet(
            $this->testSpec->transform->ref,
            function ($input) {
                return Struct::transform(
                    self::vin($input, 'data', Struct::undef()),
                    self::vin($input, 'spec', Struct::undef()),
                    self::vin($input, 'store', Struct::undef())
                );
            }
        );
    }

    // ——— transform-extra ———
    public function testTransformExtra(): void
    {
        $extraTransforms = (object) [
            '$UPPER' => function ($state) {
                $last = end($state->path);
                return strtoupper((string) $last);
            }
        ];

        $res = Struct::transform(
            (object) ['a' => 1],
            (object) [
                'x' => '`a`',
                'b' => '`$COPY`',
                'c' => '`$UPPER`',
            ],
            (object) array_merge(
                ['b' => 2],
                (array) $extraTransforms
            )
        );

        $this->assertEquals(
            self::normalizeMaps((object) [
                'x' => 1,
                'b' => 2,
                'c' => 'C',
            ]),
            self::normalizeMaps($res)
        );
    }

    // ——— validate tests ———
    public function testValidateBasic(): void
    {
        $this->testSet(
            $this->testSpec->validate->basic,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateChild(): void
    {
        $this->testSet(
            $this->testSpec->validate->child,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec'))
        );
    }

    public function testValidateExact(): void
    {
        $this->testSet(
            $this->testSpec->validate->exact,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec'))
        );
    }

    public function testValidateInvalid(): void
    {
        $count = 0;
        $this->testSet(
            $this->testSpec->validate->invalid,
            function ($input) use (&$count) {
                $count++;
                return Struct::validate(
                    self::vin($input, 'data', Struct::undef()),
                    self::vin($input, 'spec', Struct::undef())
                );
            },
            ['null' => false]
        );
        $this->assertGreaterThan(0, $count, 'validate-invalid should have run at least one test entry');
    }

    public function testValidateSpecial(): void
    {
        $this->testSet(
            $this->testSpec->validate->special,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec'), self::vin($vin, 'inj'))
        );
    }

    public function testValidateDirective(): void
    {
        $this->testSet(
            $this->testSpec->validate->directive,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateNof(): void
    {
        $this->testSet(
            $this->testSpec->validate->nof,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateAll(): void
    {
        $this->testSet(
            $this->testSpec->validate->all,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateLen(): void
    {
        $this->testSet(
            $this->testSpec->validate->len,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateRange(): void
    {
        $this->testSet(
            $this->testSpec->validate->range,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateLike(): void
    {
        $this->testSet(
            $this->testSpec->validate->like,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateRest(): void
    {
        $this->testSet(
            $this->testSpec->validate->rest,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateKeys(): void
    {
        $this->testSet(
            $this->testSpec->validate->keys,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateMatch(): void
    {
        $this->testSet(
            $this->testSpec->validate->match,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateContains(): void
    {
        $this->testSet(
            $this->testSpec->validate->contains,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateUnique(): void
    {
        $this->testSet(
            $this->testSpec->validate->unique,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateIf(): void
    {
        $this->testSet(
            $this->testSpec->validate->if,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateDefs(): void
    {
        $this->testSet(
            $this->testSpec->validate->defs,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateUnknown(): void
    {
        $this->testSet(
            $this->testSpec->validate->unknown,
            fn($vin) => Struct::validate(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    public function testValidateCustom(): void
    {
        $even = function ($inj) {
            $n = Struct::getprop($inj->dparent, $inj->key);
            if (0 !== $n % 2) {
                $inj->errs[] = 'Odd at ' . implode('.', array_slice($inj->path, 1)) . ': ' . $n;
            }
            return $n;
        };
        $errsof = function (int $n, mixed $spec) use ($even): array {
            $opts = (object) ['extra' => (object) ['$NUMBER' => $even], 'errs' => []];
            Struct::validate((object) ['n' => $n], (object) ['n' => $spec], $opts);
            return (array) $opts->errs;
        };

        $this->assertSame([], $errsof(2, '`$NUMBER`'));
        $this->assertSame(['Odd at n: 3'], $errsof(3, '`$NUMBER`'));

        // It counts in a trial too.
        $one = ['`$NOF`', 1, '`$NUMBER`'];
        $this->assertSame([], $errsof(2, $one));
        $this->assertSame(
            ['Expected field n to be exactly 1 of number, but found integer: 3.'],
            $errsof(3, $one)
        );
    }

    // ——— transform-funcval ———
    public function testTransformFuncval(): void
    {
        $f0 = fn() => 99;

        // literal value stays literal
        $this->assertEquals(
            self::normalizeMaps((object) ['x' => 1]),
            self::normalizeMaps(Struct::transform((object) [], (object) ['x' => 1]))
        );

        // function as a spec value is preserved
        $out1 = Struct::transform((object) [], (object) ['x' => $f0]);
        $this->assertSame($f0, $out1['x']);

        // backtick reference to a number field
        $this->assertEquals(
            self::normalizeMaps((object) ['x' => 1]),
            self::normalizeMaps(Struct::transform((object) ['a' => 1], (object) ['x' => '`a`']))
        );

        // backtick reference to a function field
        $res2 = Struct::transform(
            (object) ['f0' => $f0],
            (object) ['x' => '`f0`']
        );
        $this->assertSame($f0, $res2['x']);
    }

    public function testSelectBasic(): void
    {
        $this->testSet(
            $this->testSpec->select->basic,
            fn($vin) => Struct::select(self::vin($vin, 'obj'), self::vin($vin, 'query'))
        );
    }

    public function testSelectOperators(): void
    {
        $this->testSet(
            $this->testSpec->select->operators,
            fn($vin) => Struct::select(self::vin($vin, 'obj'), self::vin($vin, 'query'))
        );
    }

    public function testSelectEdge(): void
    {
        $this->testSet(
            $this->testSpec->select->edge,
            fn($vin) => Struct::select(self::vin($vin, 'obj'), self::vin($vin, 'query'))
        );
    }

    // ——— Missing minor tests ———

    public function testTypename(): void
    {
        $this->testSet($this->testSpec->minor->typename, [Struct::class, 'typename']);
    }

    public function testFlatten(): void
    {
        $this->testSet(
            $this->testSpec->minor->flatten,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $depth = self::vin($input, 'depth', null);
                return Struct::flatten($val, $depth);
            },
            true
        );
    }

    public function testFilter(): void
    {
        $checkmap = [
            'gt3' => function ($n) {
                return $n[1] > 3;
            },
            'lt3' => function ($n) {
                return $n[1] < 3;
            },
        ];
        $this->testSet(
            $this->testSpec->minor->filter,
            function ($input) use ($checkmap) {
                $val = self::vin($input, 'val', Struct::undef());
                $check = $checkmap[self::vin($input, 'check')];
                return Struct::filter($val, $check);
            },
            true
        );
    }

    public function testSetpath(): void
    {
        // omni hands these entries a PHP-array store, a copy it cannot see
        // written, so they run here over the object maps json_decode builds.
        $corpus = json_decode((string) file_get_contents(__DIR__ . '/' . self::CORPUS));
        foreach ($corpus->struct->minor->setpath->set as $entry) {
            $store = json_decode((string) json_encode($entry->in->store));
            $path = property_exists($entry->in, 'path') ? $entry->in->path : Struct::undef();
            $out = Struct::setpath($store, $path, $entry->in->val);
            if (property_exists($entry, 'out')) {
                $this->assertEquals(self::normalizeMaps($entry->out), self::normalizeMaps($out));
            }
            $this->assertSubtree($entry->match->args->{'0'}->store, $store, 'store');
        }

        $rows = [
            ['{"a":[1,2,3]}', 'a.1', 5, '{"a":[1,5,3]}'],
            ['{"a":[1,2,3]}', 'a.3', 4, '{"a":[1,2,3,4]}'],
            ['{"x":[]}', ['x', 0, 'a'], 1, '{"x":[{"a":1}]}'],
            ['{"x":{}}', ['x', 'y', 0, 'a'], 1, '{"x":{"y":[{"a":1}]}}'],
        ];
        foreach ($rows as [$json, $path, $val, $expected]) {
            $store = json_decode($json);
            Struct::setpath($store, $path, $val);
            $this->assertSame($expected, json_encode($store), json_encode($path));
        }

        // The base is read as getprop(store, base, store).
        $baserows = [
            ['{"x":[]}', 'x', [0, 'a'], '{"x":[{"a":1}]}'],
            ['{"x":null}', 'x', [0], '{"x":null,"0":1}'],
            ['{"x":{"y":1}}', 'q', ['z'], '{"x":{"y":1},"z":1}'],
        ];
        foreach ($baserows as [$json, $base, $path, $expected]) {
            $store = json_decode($json);
            Struct::setpath($store, $path, 1, ['base' => $base]);
            $this->assertSame($expected, json_encode($store), $base);
        }
    }

    private function assertSubtree(mixed $expected, mixed $actual, string $at): void
    {
        if ($expected instanceof \stdClass) {
            $this->assertIsObject($actual, $at);
            foreach (get_object_vars($expected) as $key => $val) {
                $this->assertTrue(property_exists($actual, (string) $key), $at . '.' . $key);
                $this->assertSubtree($val, $actual->{$key}, $at . '.' . $key);
            }
            return;
        }
        $this->assertSame(json_encode($expected), json_encode($actual), $at);
    }

    // ——— Edge tests ———

    public function testMinorEdgeClone(): void
    {
        $f0 = function () {
            return null;
        };
        $result = Struct::clone((object) ['a' => $f0]);
        $this->assertSame($f0, $result->a);

        $x = (object) ['y' => 1];
        $xc = Struct::clone($x);
        $this->assertEquals($x, $xc);
        $this->assertNotSame($x, $xc);
    }

    public function testMinorEdgeClonePlainData(): void
    {
        // Plain data holds no callable to restore, and a string that looks like
        // a callable placeholder stays a string.
        $val = (object) [
            'a' => '`$FUNCTION:0`',
            'b' => new ListRef(['`$FUNCTION:1`', (object) ['c' => 1]]),
            'd' => ['e' => 'x'],
        ];
        $cloned = Struct::clone($val);
        $this->assertEquals($val, $cloned);
        $this->assertSame('`$FUNCTION:0`', $cloned->a);
        $this->assertSame('`$FUNCTION:1`', $cloned->b->list[0]);
        $this->assertNotSame($val->b, $cloned->b);
        $this->assertNotSame($val->b->list[1], $cloned->b->list[1]);
    }

    public function testMinorEdgeClonePlaceholder(): void
    {
        $f0 = fn() => null;
        $val = (object) [
            'a' => '`$FUNCTION:0`',
            'b' => '`$FUNCTION:9`',
            'c' => ['`$FUNCTION:0`', $f0],
            '`$FUNCTION:0`' => 1,
            'f0' => $f0,
        ];
        $this->assertSame(get_object_vars($val), get_object_vars(Struct::clone($val)));
    }

    public function testMinorEdgeCloneClosures(): void
    {
        // Closure preserved by reference in an object.
        $fn = function ($x) {
            return $x + 1;
        };
        $obj = (object) ['a' => 1, 'f' => $fn];
        $cloned = Struct::clone($obj);
        $this->assertSame($fn, $cloned->f);
        $this->assertEquals(1, $cloned->a);
        $this->assertNotSame($obj, $cloned);

        // Closure preserved in a nested object.
        $fn2 = fn($x) => $x * 2;
        $nested = (object) ['x' => (object) ['y' => $fn2, 'z' => 3]];
        $clonedNested = Struct::clone($nested);
        $this->assertSame($fn2, $clonedNested->x->y);
        $this->assertEquals(3, $clonedNested->x->z);
        $this->assertNotSame($nested->x, $clonedNested->x);

        // Closure preserved in an array.
        $fn3 = function () {
            return 'hello';
        };
        $arr = [$fn3, 1, 'two'];
        $clonedArr = Struct::clone($arr);
        $this->assertSame($fn3, $clonedArr[0]);
        $this->assertEquals(1, $clonedArr[1]);
        $this->assertEquals('two', $clonedArr[2]);

        // Multiple closures preserved independently.
        $fnA = function () {
            return 'A';
        };
        $fnB = function () {
            return 'B';
        };
        $multi = (object) ['a' => $fnA, 'b' => $fnB, 'c' => 99];
        $clonedMulti = Struct::clone($multi);
        $this->assertSame($fnA, $clonedMulti->a);
        $this->assertSame($fnB, $clonedMulti->b);
        $this->assertNotSame($fnA, $fnB);
        $this->assertEquals(99, $clonedMulti->c);

        // String that happens to be a callable name is NOT treated as a
        // function — it must remain an ordinary string after clone.
        $strCallable = (object) ['a' => 'strlen', 'b' => 'array_map'];
        $clonedStr = Struct::clone($strCallable);
        $this->assertIsString($clonedStr->a);
        $this->assertEquals('strlen', $clonedStr->a);
        $this->assertIsString($clonedStr->b);
        $this->assertEquals('array_map', $clonedStr->b);

        // String that looks like a function placeholder is not corrupted.
        $placeholder = (object) ['v' => '`$FUNCTION:0`'];
        $clonedPlaceholder = Struct::clone($placeholder);
        $this->assertEquals('`$FUNCTION:0`', $clonedPlaceholder->v);

        // Invokable object preserved by reference.
        $invokable = new class {
            public function __invoke(): string
            {
                return 'invoked';
            }
        };
        $objWithInvokable = (object) ['f' => $invokable];
        $clonedInvokable = Struct::clone($objWithInvokable);
        $this->assertSame($invokable, $clonedInvokable->f);

        // Bare closure as top-level value.
        $topFn = function () {
            return 42;
        };
        $clonedTopFn = Struct::clone($topFn);
        $this->assertSame($topFn, $clonedTopFn);

        // Null and scalars still clone correctly alongside closures.
        $mixed = (object) ['f' => $fn, 'n' => null, 's' => 'text', 'i' => 7];
        $clonedMixed = Struct::clone($mixed);
        $this->assertSame($fn, $clonedMixed->f);
        $this->assertNull($clonedMixed->n);
        $this->assertEquals('text', $clonedMixed->s);
        $this->assertEquals(7, $clonedMixed->i);
    }

    public function testMinorEdgeGetelem(): void
    {
        $this->assertEquals(2, Struct::getelem([], 1, function () {
            return 2;
        }));
    }

    public function testMinorEdgeItems(): void
    {
        $a0 = [11, 22, 33];
        $this->assertEquals([['0', 11], ['1', 22], ['2', 33]], Struct::items($a0));
    }

    public function testMinorEdgeJsonify(): void
    {
        $this->assertEquals('null', Struct::jsonify(function () {
            return 1;
        }));
    }

    public function testMinorEdgeJsonifyNonFinite(): void
    {
        $flat = (object) ['indent' => 0];
        $this->assertSame('null', Struct::jsonify(NAN));
        $this->assertSame('null', Struct::jsonify(INF));
        $this->assertSame('null', Struct::jsonify(-INF, $flat));
        $this->assertSame("[\n  1,\n  null\n]", Struct::jsonify([1, -INF]));
        $this->assertSame('[1,null]', Struct::jsonify([1, -INF], $flat));
        $this->assertSame("{\n  \"a\": null\n}", Struct::jsonify((object) ['a' => NAN]));
        $this->assertSame('{"a":null}', Struct::jsonify((object) ['a' => NAN], $flat));
    }

    public function testMinorEdgeKeysof(): void
    {
        $a0 = [11, 22, 33];
        $this->assertEquals(['0', '1', '2'], Struct::keysof($a0));
    }

    public function testMinorEdgeSetpath(): void
    {
        $x = (object) ['y' => (object) ['z' => 1, 'q' => 2]];
        $result = Struct::setpath($x, 'y.q', Struct::DELETE);
        $this->assertEquals((object) ['z' => 1], $result);
        $this->assertEquals((object) ['y' => (object) ['z' => 1]], $x);
    }

    public function testMinorEdgeStringify(): void
    {
        $this->assertEquals('__STRINGIFY_FAILED__', Struct::stringify(fopen('php://memory', 'r')));

        $f = fn () => 1;
        $this->assertEquals('<function>', Struct::stringify($f));
        $this->assertEquals('{a:<function>,b:1}', Struct::stringify((object) ['b' => 1, 'a' => $f]));
        $this->assertEquals('[<function>,{c:<function>}]', Struct::stringify([$f, (object) ['c' => $f]]));
    }

    public function testMinorEdgeTypify(): void
    {
        $this->assertEquals(Struct::T_noval, Struct::typify(Struct::undef()));
        $this->assertEquals(Struct::T_scalar | Struct::T_null, Struct::typify(null));
        $this->assertEquals(Struct::T_scalar | Struct::T_function, Struct::typify(function () {
            return null;
        }));
    }

    // ——— Merge depth ———

    public function testMergeDepth(): void
    {
        $this->testSet(
            $this->testSpec->merge->depth,
            function ($input) {
                $val = self::vin($input, 'val', Struct::undef());
                $depth = self::vin($input, 'depth', null);
                return Struct::merge($val, $depth);
            },
            true
        );
    }

    // ——— Walk copy and depth ———

    public function testWalkCopy(): void
    {
        $cur = [];
        $walkcopy_before = function ($key, $val, $_parent, $path) use (&$cur) {
            if ($key === null) {
                $cur = [];
                $cur[0] = Struct::ismap($val) ? new \stdClass() : (Struct::islist($val) ? [] : $val);
                return $val;
            }

            $v = $val;
            $i = Struct::size($path);

            if (Struct::isnode($v)) {
                $v = Struct::ismap($v) ? new \stdClass() : [];
                $cur[$i] = $v;
            }

            Struct::setprop($cur[$i - 1], $key, $v);

            return $val;
        };

        $walkcopy_after = function ($key, $val, $_parent, $path) use (&$cur) {
            if ($key === null) {
                return $val;
            }
            $i = Struct::size($path);
            if (Struct::isnode($val)) {
                Struct::setprop($cur[$i - 1], $key, $cur[$i]);
            }
            return $val;
        };

        $this->testSet(
            $this->testSpec->walk->copy,
            function ($vin) use (&$cur, $walkcopy_before, $walkcopy_after) {
                Struct::walk($vin, $walkcopy_before, $walkcopy_after);
                return $cur[0];
            },
            true
        );
    }

    public function testWalkDepth(): void
    {
        $this->testSet(
            $this->testSpec->walk->depth,
            function ($vin) {
                // An entry's `in` is a map, which omni delivers as an array.
                if (Struct::undef() === self::vin($vin, 'src', Struct::undef())) {
                    return null;
                }
                $top = null;
                $cur = null;
                $copy = function ($key, $val, $_parent, $_path) use (&$top, &$cur) {
                    if ($key === null || Struct::isnode($val)) {
                        $child = Struct::islist($val) ? [] : new \stdClass();
                        if ($key === null) {
                            $top = $child;
                            $cur = $child;
                        } else {
                            Struct::setprop($cur, $key, $child);
                            $cur = $child;
                        }
                    } else {
                        Struct::setprop($cur, $key, $val);
                    }
                    return $val;
                };
                $maxdepth = self::vin($vin, 'maxdepth', null);
                Struct::walk(self::vin($vin, 'src'), $copy, null, $maxdepth);
                return $top;
            },
            ['null' => false]
        );
    }

    // ——— Validate edge ———

    public function testValidateEdge(): void
    {
        $inj = (object) ['errs' => []];
        Struct::validate((object) ['x' => 1], (object) ['x' => '`$INSTANCE`'], $inj);
        $this->assertSame('Expected field x to be instance, but found integer: 1.', $inj->errs[0]);

        $inj = (object) ['errs' => []];
        Struct::validate((object) ['x' => new \stdClass()], (object) ['x' => '`$INSTANCE`'], $inj);
        $this->assertSame('Expected field x to be instance, but found map: {}.', $inj->errs[0]);

        $inj = (object) ['errs' => []];
        Struct::validate((object) ['x' => []], (object) ['x' => '`$INSTANCE`'], $inj);
        $this->assertSame('Expected field x to be instance, but found list: [].', $inj->errs[0]);

        $c = new class {
        };
        $inj = (object) ['errs' => []];
        Struct::validate((object) ['x' => $c], (object) ['x' => '`$INSTANCE`'], $inj);
        $this->assertCount(0, $inj->errs);
    }

    public function testValidateNamesFunctionValuedKey(): void
    {
        $spec = (object) ['a' => [
            '`$NOF`',
            (object) ['min' => 1],
            (object) ['sink' => ['`$NOF`', (object) ['min' => 1], '`$FUNCTION`', '`$NIL`']],
            '`$NIL`',
        ]];
        $data = (object) ['a' => (object) ['snk' => fn () => 1]];
        try {
            Struct::validate($data, $spec);
            $this->fail('validate accepted a stray key');
        } catch (\Exception $e) {
            $this->assertStringContainsString('found map: {snk:<function>}', $e->getMessage());
        }
    }

    public function testValidateChildOneErrorPerFailure(): void
    {
        $cases = [
            [(object) ['x' => 1], (object) ['x' => (object) ['`$CHILD`' => '`$NUMBER`']]],
            [(object) ['x' => 1], (object) ['x' => ['`$CHILD`', '`$NUMBER`']]],
            [1, (object) ['`$CHILD`' => '`$NUMBER`']],
            [1, ['`$CHILD`', '`$NUMBER`']],
        ];
        foreach ($cases as [$data, $spec]) {
            $inj = (object) ['errs' => []];
            Struct::validate($data, $spec, $inj);
            $this->assertCount(1, $inj->errs, json_encode($inj->errs));
        }
    }

    public function testValidateNofIntegralDecimalCount(): void
    {
        // A PHP float 2.0 is the JavaScript number 2, so it is a valid count.
        $specs = ['`$NUMBER`', '`$INTEGER`', '`$STRING`'];
        $this->assertSame(3, Struct::validate(3, ['`$NOF`', 2.0, ...$specs]));
        $this->assertSame(3, Struct::validate(3, ['`$NOF`', (object) ['min' => 1.0, 'max' => 2.0], ...$specs]));
        $this->assertSame('x', Struct::validate('x', ['`$NOF`', 0.0, '`$NUMBER`']));

        $inj = (object) ['errs' => []];
        Struct::validate('x', ['`$NOF`', 2.0, ...$specs], $inj);
        $this->assertSame(['Expected exactly 2 of number, integer, string, but found string: x.'], $inj->errs);

        $inj = (object) ['errs' => []];
        Struct::validate('x', ['`$NOF`', (object) ['min' => 2.0], ...$specs], $inj);
        $this->assertSame(['Expected at least 2 of number, integer, string, but found string: x.'], $inj->errs);

        $inj = (object) ['errs' => []];
        Struct::validate(3, ['`$NOF`', 1.5, '`$NUMBER`'], $inj);
        $this->assertSame(['The $NOF validator at field <root> has an invalid count: 1.5.'], $inj->errs);
    }

    // ——— Transform apply and format ———

    public function testTransformApply(): void
    {
        $this->testSet(
            $this->testSpec->transform->apply,
            fn($vin) => Struct::transform(self::vin($vin, 'data'), self::vin($vin, 'spec'))
        );
    }

    public function testTransformEdgeApply(): void
    {
        // Was `$this->assertTrue(true)` with a TODO comment - a test that
        // passed while asserting nothing. Marked incomplete instead, so it
        // shows up as work rather than as coverage.
        $this->markTestIncomplete('no corpus group; transform/apply is covered by testTransformApply');
    }

    public function testTransformFormat(): void
    {
        $this->testSet(
            $this->testSpec->transform->format,
            fn($vin) => Struct::transform(self::vin($vin, 'data'), self::vin($vin, 'spec')),
            ['null' => false]
        );
    }

    // ——— Validate: an empty [] is a LIST, and a map spec rejects it ———

    public function testValidateEmptyArrayAgainstMapSpec(): void
    {
        // PHP's [] is ambiguous to the eye but not to this port: `ismap([])`
        // is false and `islist([])` is true. Validation used to make an
        // exception for it - an empty [] passed a map spec - which contradicted
        // both `ismap` and the shared corpus (`validate/basic`, the entry
        // expecting "Expected field c2 to be map, but found list: []").
        //
        // The corpus is the contract, so the exception is gone. A caller who
        // means an empty MAP writes `new stdClass()`, which is what `ismap` has
        // always required. Verified against canonical JavaScript: every case
        // below produces the same errors, and case 5 the same value, there.

        $spec = (object) ['allow' => (object) ['method' => 'GET', 'op' => 'create']];
        $validate = function ($data, $spec) {
            $errs = [];
            $injdef = (object) ['errs' => &$errs];
            $result = Struct::validate($data, $spec, $injdef);
            return [$errs, $result];
        };

        // Case 1: an empty [] against a map spec is a type mismatch.
        [$errs, $result] = $validate((object) ['allow' => []], $spec);
        $this->assertSame(
            ['Expected field allow to be map, but found list: [].'],
            $errs,
            'an empty [] is a list, and a map spec must reject it'
        );
        // validate() delegates to transform(), which returns associative
        // arrays at the public boundary.
        $this->assertIsArray($result);

        // Case 2: the same nested, reported per field.
        [$errs2] = $validate(
            (object) ['config' => (object) ['db' => [], 'cache' => []]],
            (object) ['config' => (object) [
                'db' => (object) ['host' => 'localhost'],
                'cache' => (object) ['ttl' => 300],
            ]]
        );
        $this->assertSame(
            [
                'Expected field config.cache to be map, but found list: [].',
                'Expected field config.db to be map, but found list: [].',
            ],
            $errs2,
            'nested empty [] is reported per field'
        );

        // Case 3: stdClass is the way to spell an empty map, and it passes.
        [$errs3] = $validate((object) ['allow' => (object) []], $spec);
        $this->assertEmpty($errs3, 'an empty stdClass IS a map and must validate');

        // Case 4: a non-empty list is rejected the same way, and prints its
        // contents - the only difference from case 1 is the value in the text.
        [$errs4] = $validate((object) ['allow' => [1, 2, 3]], $spec);
        $this->assertSame(
            ['Expected field allow to be map, but found list: [1,2,3].'],
            $errs4,
            'a non-empty list against a map spec is the same mismatch'
        );

        // Case 5: merge-then-validate. `merge` itself yields a LIST here - the
        // later empty [] replaces the earlier map, being a different type - so
        // validation reports the mismatch. Canonical JavaScript produces this
        // merged value, this error, and this result, identically.
        $merged = Struct::merge([
            (object) ['allow' => (object) ['method' => 'GET', 'op' => 'create'], 'timeout' => 30000],
            (object) ['allow' => [], 'timeout' => 5000],
            (object) [],
        ]);
        $this->assertTrue(Struct::islist(Struct::getprop($merged, 'allow')), 'merge yields a list');

        $optspec = (object) [
            'allow' => (object) [
                'method' => 'GET,PUT,POST',
                'op' => 'create,update,load',
            ],
            'timeout' => 30000,
        ];
        [$errs5, $result5] = $validate($merged, $optspec);
        $this->assertSame(
            ['Expected field allow to be map, but found list: [].'],
            $errs5,
            'merge-then-validate reports the mismatch merge created'
        );
        // The spec defaults are still filled in, mismatch notwithstanding.
        $this->assertSame('create,update,load', $result5['allow']['op'] ?? null);
        $this->assertSame(5000, $result5['timeout'] ?? null);

        // Case 6: a ListRef is a list however empty it is.
        [$errs6] = $validate((object) ['allow' => new ListRef([])], $spec);
        $this->assertSame(
            ['Expected field allow to be map, but found list: [].'],
            $errs6,
            'an empty ListRef is a list too'
        );
    }

    public function testStrkeyNumbers(): void
    {
        $rows = [
            [9007199254740993, '9007199254740993'],
            [1e15, '1000000000000000'],
            [123456789012345.0, '123456789012345'],
            [1e19, '10000000000000000000'],
            [-1e19, '-10000000000000000000'],
            [-2.5, '-3'],
            [-0.0, '0'],
            [NAN, ''],
        ];
        foreach ($rows as [$num, $key]) {
            $this->assertSame($key, Struct::strkey($num));
        }
        $this->assertSame('a.9007199254740993.-3', Struct::pathify(['a', 9007199254740993, -2.5]));
        $ids = [9007199254740992, 9007199254740993, 5, 5.0, -0.0];
        $this->assertEquals($ids, Struct::expand(Struct::condense($ids)));
        $this->assertSame(9007199254740993, Struct::expand(Struct::condense($ids))[1]);
    }

    public function testSelectAlts(): void
    {
        $this->testSet(
            $this->testSpec->select->alts,
            fn($vin) => Struct::select(self::vin($vin, 'obj'), self::vin($vin, 'query'))
        );
    }

    public function testSelectNullkey(): void
    {
        $this->testSet(
            $this->testSpec->select->nullkey,
            fn($vin) => Struct::select(self::vin($vin, 'obj'), self::vin($vin, 'query')),
            ['null' => false]
        );
    }

    // `condense`, `expand` and `iscondensed` have no methods on purpose: they
    // are canonical-TypeScript-only by design (tools/check_parity.py lists
    // them under PENDING_PORT), so their 37 corpus entries have no php
    // subject to run against.
}
