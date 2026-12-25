<?php

// A member name that begins with U+0000. JSON can spell one and an array holds
// it as a key, but PHP refuses `$object->$name` for it. Every call runs with
// its maps as arrays and again as objects, and each expected answer is the one
// the canonical TypeScript gives for the same call.

require_once __DIR__ . '/../src/Struct.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use Voxgig\Struct\Struct;

class NulNameTest extends TestCase
{
    private const Z = "\0";

    /** @return array<string, mixed> */
    private static function data(): array
    {
        $z = self::Z;
        return [$z . 'a' => 1, 'b' => 2, $z . 'c' => [$z . 'd' => 3, 'e' => [[$z . 'f' => 4]]]];
    }

    /**
     * Each call takes $m, which turns the literal maps of a row into the form under test.
     *
     * @return array<string, array{0: callable, 1: mixed}>
     */
    public static function calls(): array
    {
        $z = self::Z;
        $data = self::data();
        $inner = [$z . 'd' => 3, 'e' => [[$z . 'f' => 4]]];
        $tagged = fn (mixed $key): array => [$z . 'a' => 1, 'b' => 2, $z . 'c' => $inner, '$KEY' => $key];
        $records = ['r' => $data, 's' => [$z . 'a' => 2, 'b' => 3]];

        return [
            'clone' => [fn ($m) => Struct::clone($m($data)), $data],
            'keysof' => [fn ($m) => Struct::keysof($m($data)), [$z . 'a', $z . 'c', 'b']],
            'items' => [fn ($m) => Struct::items($m($data)), [[$z . 'a', 1], [$z . 'c', $inner], ['b', 2]]],
            'haskey' => [fn ($m) => Struct::haskey($m($data), $z . 'a'), true],
            'haskey, absent' => [fn ($m) => Struct::haskey($m($data), $z . 'zz'), false],
            'getprop' => [fn ($m) => Struct::getprop($m($data), $z . 'a'), 1],
            'getprop, absent' => [fn ($m) => Struct::getprop($m($data), $z . 'zz', 'alt'), 'alt'],
            'getpath' => [fn ($m) => Struct::getpath($m($data), $z . 'c.' . $z . 'd'), 3],
            'getpath, parts' => [fn ($m) => Struct::getpath($m($data), [$z . 'c', 'e', '0', $z . 'f']), 4],
            'setprop, new' => [
                function ($m) use ($data, $z) {
                    $map = $m($data);
                    return Struct::setprop($map, $z . 'n', 9);
                },
                [$z . 'a' => 1, 'b' => 2, $z . 'c' => $inner, $z . 'n' => 9],
            ],
            'setprop, held' => [
                function ($m) use ($data, $z) {
                    $map = $m($data);
                    return Struct::setprop($map, $z . 'a', 9);
                },
                [$z . 'a' => 9, 'b' => 2, $z . 'c' => $inner],
            ],
            'delprop' => [fn ($m) => Struct::delprop($m($data), $z . 'a'), ['b' => 2, $z . 'c' => $inner]],
            'delprop, absent' => [fn ($m) => Struct::delprop($m($data), $z . 'zz'), $data],
            'setpath' => [
                fn ($m) => Struct::setpath($m($data), $z . 'c.' . $z . 'n', 5),
                [$z . 'd' => 3, 'e' => [[$z . 'f' => 4]], $z . 'n' => 5],
            ],
            'setpath, new parts' => [
                fn ($m) => Struct::setpath($m($data), [$z . 'x', $z . 'y'], 5),
                [$z . 'y' => 5],
            ],
            'merge, over' => [
                fn ($m) => Struct::merge([$m($data), $m([$z . 'a' => 7, $z . 'c' => [$z . 'g' => 8]])]),
                [$z . 'a' => 7, 'b' => 2, $z . 'c' => [$z . 'd' => 3, 'e' => [[$z . 'f' => 4]], $z . 'g' => 8]],
            ],
            'merge, under' => [
                fn ($m) => Struct::merge([$m(['b' => 1]), $m($data)]),
                ['b' => 2, $z . 'a' => 1, $z . 'c' => $inner],
            ],
            'inject' => [
                fn ($m) => Struct::inject(
                    $m(['y' => '`' . $z . 'a`', 'z' => '`' . $z . 'c.' . $z . 'd`', $z . 'k' => '`b`']),
                    $m($data)
                ),
                ['y' => 1, 'z' => 3, $z . 'k' => 2],
            ],
            'transform' => [fn ($m) => Struct::transform($m($data), $m(['y' => '`b`'])), ['y' => 2]],
            'transform, to such a name' => [
                fn ($m) => Struct::transform($m($data), $m([$z . 'q' => '`' . $z . 'a`', 'r' => '`' . $z . 'c`'])),
                [$z . 'q' => 1, 'r' => $inner],
            ],
            'transform, $COPY' => [
                fn ($m) => Struct::transform($m($data), $m([$z . 'a' => '`$COPY`', 'b' => '`$COPY`'])),
                [$z . 'a' => 1, 'b' => 2],
            ],
            'transform, $DELETE' => [
                fn ($m) => Struct::transform($m($data), $m([$z . 'a' => '`$DELETE`', 'b' => '`$COPY`'])),
                ['b' => 2],
            ],
            'transform, $MERGE' => [
                fn ($m) => Struct::transform($m($data), $m(['`$MERGE`' => '`' . $z . 'c`', 'z' => 1])),
                ['z' => 1, $z . 'd' => 3, 'e' => [[$z . 'f' => 4]]],
            ],
            'transform, $EACH' => [
                fn ($m) => Struct::transform(
                    $m([$z . 'a' => ['x' => 1], $z . 'b' => ['x' => 2]]),
                    ['`$EACH`', '', $m(['k' => '`$KEY`'])]
                ),
                [['k' => $z . 'a'], ['k' => $z . 'b']],
            ],
            'transform, nested' => [
                fn ($m) => Struct::transform(
                    $m($data),
                    $m([$z . 'x' => [$z . 'y' => [$z . 'z' => '`' . $z . 'c.' . $z . 'd`']]])
                ),
                [$z . 'x' => [$z . 'y' => [$z . 'z' => 3]]],
            ],
            'validate, open' => [
                fn ($m) => Struct::validate($m($data), $m(['`$OPEN`' => true])),
                [$z . 'a' => 1, $z . 'c' => $inner, 'b' => 2],
            ],
            'validate, shape' => [
                fn ($m) => Struct::validate(
                    $m($data),
                    $m([$z . 'a' => '`$NUMBER`', 'b' => '`$INTEGER`', $z . 'c' => ['`$OPEN`' => true]])
                ),
                $data,
            ],
            'validate, $CHILD' => [
                fn ($m) => Struct::validate(
                    $m([$z . 'c' => [$z . 'p' => 1, $z . 'q' => 2]]),
                    $m([$z . 'c' => ['`$CHILD`' => '`$NUMBER`']])
                ),
                [$z . 'c' => [$z . 'p' => 1, $z . 'q' => 2]],
            ],
            'validate, defaults' => [
                fn ($m) => Struct::validate(
                    $m(['b' => 1]),
                    $m([$z . 'a' => 5, 'b' => '`$NUMBER`', $z . 'c' => [$z . 'd' => 'x']])
                ),
                [$z . 'a' => 5, 'b' => 1, $z . 'c' => [$z . 'd' => 'x']],
            ],
            'select' => [fn ($m) => Struct::select($m($records), $m(['b' => 2])), [$tagged('r')]],
            'select, by such a name' => [
                fn ($m) => Struct::select($m($records), $m([$z . 'a' => 1])),
                [$tagged('r')],
            ],
            'select, nested' => [
                fn ($m) => Struct::select($m($records), $m([$z . 'c' => [$z . 'd' => 3]])),
                [$tagged('r')],
            ],
            'select, $OR' => [
                fn ($m) => Struct::select($m($records), $m(['`$OR`' => [[$z . 'a' => 2], ['b' => 2]]])),
                [$tagged('r'), [$z . 'a' => 2, 'b' => 3, '$KEY' => 's']],
            ],
            'select, under such a name' => [
                fn ($m) => Struct::select($m([$z . 'r' => $data, $z . 's' => ['b' => 3]]), $m(['b' => 2])),
                [$tagged($z . 'r')],
            ],
            'stringify' => [
                fn ($m) => Struct::stringify($m($data)),
                '{\u0000a:1,\u0000c:{\u0000d:3,e:[{\u0000f:4}]},b:2}',
            ],
            'jsonify' => [
                fn ($m) => Struct::jsonify($m($data), ['indent' => 0]),
                '{"\u0000a":1,"b":2,"\u0000c":{"\u0000d":3,"e":[{"\u0000f":4}]}}',
            ],
            'jsonify, indented' => [
                fn ($m) => Struct::jsonify($m([$z . 'a' => 1, 'b' => [$z . 'c' => 2]])),
                "{\n  \"\\u0000a\": 1,\n  \"b\": {\n    \"\\u0000c\": 2\n  }\n}",
            ],
            'isempty' => [fn ($m) => Struct::isempty($m([$z . 'a' => 1])), false],
            'size' => [fn ($m) => Struct::size($m($data)), 3],
            'ismap' => [fn ($m) => Struct::ismap($m($data)), true],
            'jm' => [fn ($m) => Struct::jm($z . 'a', 1, 'b', 2, $z . 'a', 3), [$z . 'a' => 3, 'b' => 2]],
            'expand' => [
                fn ($m) => Struct::expand(Struct::condense($m($data))),
                [$z . 'a' => 1, $z . 'c' => $inner, 'b' => 2],
            ],
            'getpath, condensed' => [
                fn ($m) => Struct::getpath(Struct::condense($m($data)), $z . 'c.' . $z . 'd'),
                3,
            ],
            'walk' => [fn ($m) => Struct::walk($m($data), fn ($key, $val) => $val), $data],
            'walk, paths' => [
                function ($m) use ($data) {
                    $paths = [];
                    Struct::walk($m($data), function ($key, $val, $parent, $path) use (&$paths) {
                        $paths[] = implode('/', $path);
                        return $val;
                    });
                    return $paths;
                },
                ['', $z . 'a', $z . 'c', $z . 'c/' . $z . 'd', $z . 'c/e', $z . 'c/e/0', $z . 'c/e/0/' . $z . 'f', 'b'],
            ],
            'filter' => [fn ($m) => Struct::filter($m($data), fn ($item) => true), [1, $inner, 2]],
        ];
    }

    #[DataProvider('calls')]
    public function testMapsAsArrays(callable $call, mixed $expected): void
    {
        $this->assertSame($expected, self::plain(self::quietly(fn () => $call(fn ($val) => $val))));
    }

    #[DataProvider('calls')]
    public function testMapsAsObjects(callable $call, mixed $expected): void
    {
        $this->assertSame($expected, self::plain(self::quietly(fn () => $call([self::class, 'objects']))));
    }

    /** @return array<string, array{0: mixed, 1: mixed, 2: string}> */
    public static function refusals(): array
    {
        $z = self::Z;
        $data = self::data();
        return [
            'a wrong type' => [
                $data,
                [$z . 'a' => '`$STRING`', 'b' => 2, $z . 'c' => ['`$OPEN`' => true]],
                'Expected field ' . $z . 'a to be string, but found integer: 1.',
            ],
            'a name the shape lacks' => [
                $data,
                ['b' => 2],
                'Unexpected keys at field <root>: ' . $z . 'a, ' . $z . 'c',
            ],
            'a wrong child' => [
                [$z . 'c' => [$z . 'p' => 1, $z . 'q' => 'x']],
                [$z . 'c' => ['`$CHILD`' => '`$NUMBER`']],
                'Expected field ' . $z . 'c.' . $z . 'q to be number, but found string: x.',
            ],
        ];
    }

    #[DataProvider('refusals')]
    public function testValidateNamesTheField(mixed $data, mixed $shape, string $message): void
    {
        foreach ([fn ($val) => $val, [self::class, 'objects']] as $form) {
            try {
                self::quietly(fn () => Struct::validate($form($data), $form($shape)));
                $this->fail('validate took the data');
            } catch (\Exception $refusal) {
                $this->assertStringContainsString($message, $refusal->getMessage());
            }
        }
    }

    public function testSetpropAndDelpropChangeTheObjectItself(): void
    {
        $map = (object) ['b' => 2];
        $holder = ['held' => $map];

        self::quietly(fn () => Struct::setprop($map, self::Z . 'n', 9));
        $this->assertSame(['b' => 2, self::Z . 'n' => 9], (array) $holder['held']);

        self::quietly(fn () => Struct::setprop($map, self::Z . 'n', 10));
        $this->assertSame(['b' => 2, self::Z . 'n' => 10], (array) $holder['held']);

        $this->assertSame($map, self::quietly(fn () => Struct::delprop($map, self::Z . 'n')));
        $this->assertSame(['b' => 2], (array) $holder['held']);

        self::quietly(fn () => Struct::delprop($map, self::Z . 'n'));
        $this->assertSame(['b' => 2], (array) $holder['held']);
    }

    public function testSetpathWritesIntoAnArrayHeldUnderSuchAName(): void
    {
        $store = (object) [self::Z . 'a' => ['x' => 1], 'b' => ['x' => 1]];

        self::quietly(fn () => Struct::setpath($store, [self::Z . 'a', 'y'], 2));
        self::quietly(fn () => Struct::setpath($store, ['b', 'y'], 2));

        $this->assertSame([self::Z . 'a' => ['x' => 1, 'y' => 2], 'b' => ['x' => 1, 'y' => 2]], (array) $store);
    }

    public function testACopyOfAnObjectIsAnObject(): void
    {
        $map = (object) [self::Z . 'a' => 1, 'b' => (object) [self::Z . 'c' => 2]];

        $copy = self::quietly(fn () => Struct::clone($map));

        $this->assertInstanceOf(\stdClass::class, $copy);
        $this->assertNotSame($map, $copy);
        $this->assertInstanceOf(\stdClass::class, $copy->b);
        $this->assertSame([self::Z . 'a' => 1, 'b' => [self::Z . 'c' => 2]], self::plain($copy));
    }

    public static function objects(mixed $val): mixed
    {
        if (!is_array($val)) {
            return $val;
        }
        $out = array_map([self::class, 'objects'], $val);
        return array_is_list($val) ? $out : (object) $out;
    }

    private static function plain(mixed $val): mixed
    {
        if ($val instanceof \stdClass) {
            $val = (array) $val;
        }
        return is_array($val) ? array_map([self::class, 'plain'], $val) : $val;
    }

    /** Runs $call, and fails it on anything PHP would say aloud. */
    private static function quietly(callable $call): mixed
    {
        set_error_handler(function (int $level, string $message): bool {
            if (0 === (error_reporting() & $level)) {
                return true;
            }
            throw new \ErrorException($message, 0, $level);
        });
        try {
            return $call();
        } finally {
            restore_error_handler();
        }
    }
}
