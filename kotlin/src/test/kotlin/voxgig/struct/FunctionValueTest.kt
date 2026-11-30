package voxgig.struct

import java.util.concurrent.Callable
import java.util.function.BiFunction
import java.util.function.Consumer
import java.util.function.IntConsumer
import java.util.function.LongSupplier
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

// Function values are outside the JSON corpus, so these pin them here.
class FunctionValueTest {
    fun interface Sink {
        fun accept(value: Any?)
    }

    private class Data

    private fun twice(x: Int): Int = x * 2

    private fun sinkSpec(): MutableMap<String, Any?> =
        Struct.jm("sink", Struct.jt("`\$NOF`", Struct.jm("min", 1), "`\$FUNCTION`", "`\$NIL`"))

    private fun callbacks(): List<Any> =
        listOf(
            { x: Any? -> x },
            ::twice,
            Consumer<Any?> { },
            IntConsumer { },
            LongSupplier { 1L },
            BiFunction<Any?, Any?, Any?> { a, _ -> a },
            Runnable { },
            Callable { 1 },
            Sink { },
        )

    @Test
    fun jvmCallbacksAreFunctions() {
        for (f in callbacks()) {
            val name = f.javaClass.name
            assertTrue(Struct.isfunc(f), name)
            assertEquals(Struct.T_SCALAR or Struct.T_FUNCTION, Struct.typify(f), name)
            val out = Struct.validate(Struct.jm("sink", f), sinkSpec()) as Map<*, *>
            assertSame(f, out["sink"], name)
            assertSame(f, (Struct.clone(Struct.jm("f", f)) as Map<*, *>)["f"], name)
        }
    }

    @Test
    fun instancesAreNotFunctions() {
        val data = Data()
        assertFalse(Struct.isfunc(data))
        assertFalse(Struct.isfunc(Struct.UNDEF))
        assertEquals(Struct.T_NODE or Struct.T_INSTANCE, Struct.typify(data))
        // A value class implementing a functional interface is still an instance.
        for (v in listOf(java.time.LocalDate.of(2026, 1, 2), Thread())) {
            assertFalse(Struct.isfunc(v), v.javaClass.name)
            assertEquals(Struct.T_NODE or Struct.T_INSTANCE, Struct.typify(v), v.javaClass.name)
        }
        val err =
            assertFailsWith<IllegalArgumentException> {
                Struct.validate(Struct.jm("sink", data), sinkSpec())
            }
        assertTrue(err.message!!.contains("found instance"), err.message)
    }

    @Test
    fun stringifyNamesFunctions() {
        val f = Consumer<Any?> { }
        assertEquals("<function>", Struct.stringify(f))
        assertEquals("{a:<function>,b:1}", Struct.stringify(Struct.jm("b", 1, "a", f)))
        assertEquals("[<function>,{c:<function>}]", Struct.stringify(Struct.jt(f, Struct.jm("c", f))))
    }

    @Test
    fun validateNamesFunctionValuedKey() {
        val spec = Struct.jm("a", Struct.jt("`\$NOF`", Struct.jm("min", 1), sinkSpec(), "`\$NIL`"))
        val f = Consumer<Any?> { }
        val err =
            assertFailsWith<IllegalArgumentException> {
                Struct.validate(Struct.jm("a", Struct.jm("snk", f)), spec)
            }
        assertTrue(err.message!!.contains("found map: {snk:<function>}"), err.message)
    }
}
