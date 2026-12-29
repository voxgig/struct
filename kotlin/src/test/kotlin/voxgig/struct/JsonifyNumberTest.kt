package voxgig.struct

import java.math.BigDecimal
import java.math.BigInteger
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals

// The extremes of a double and the JVM number types, which the JSON corpus cannot hold.
class JsonifyNumberTest {
    private fun json(value: Any?): String = Struct.jsonify(value, mapOf("indent" to 0))

    @Test
    fun doubleIsWrittenAsJsonStringifyWritesIt() {
        val rows =
            listOf(
                53.3498053 to "53.3498053",
                -53.3498053 to "-53.3498053",
                1234567.89 to "1234567.89",
                1999.995 to "1999.995",
                0.000123456789 to "0.000123456789",
                1765432109876.5 to "1765432109876.5",
                0.1234567890123456 to "0.1234567890123456",
                0.30000000000000004 to "0.30000000000000004",
                1e15 to "1000000000000000",
                1e21 to "1e+21",
                1.5e-7 to "1.5e-7",
                0.000001 to "0.000001",
                123e-20 to "1.23e-18",
                4503599627370495.5 to "4503599627370495.5",
                9007199254740993.0 to "9007199254740992",
                1152921504606846976.0 to "1152921504606847000",
                Double.MIN_VALUE to "5e-324",
                java.lang.Double.MIN_NORMAL to "2.2250738585072014e-308",
                Double.MAX_VALUE to "1.7976931348623157e+308",
                -Double.MAX_VALUE to "-1.7976931348623157e+308",
                // The nearest sixteen digits do not read back; the sixteen above do.
                Math.scalb(1.0, -1017) to "7.120236347223045e-307",
                -0.0 to "0",
                Double.NaN to "null",
                Double.POSITIVE_INFINITY to "null",
                Double.NEGATIVE_INFINITY to "null",
            )
        for ((num, text) in rows) {
            assertEquals(text, json(num), num.toString())
        }
    }

    @Test
    fun integerTypesKeepTheirDigits() {
        assertEquals("1765432109876543210", json(1765432109876543210L))
        assertEquals("9007199254740993", json(9007199254740993L))
        assertEquals("-9223372036854775808", json(Long.MIN_VALUE))
        assertEquals("2147483647", json(Int.MAX_VALUE))
        assertEquals("-7", json((-7).toShort()))
        assertEquals("5", json(5.toByte()))
        assertEquals("123456789012345678901234567890", json(BigInteger("123456789012345678901234567890")))
        assertEquals("1999.995", json(BigDecimal("1999.995")))
        assertEquals("1E+3", json(BigDecimal("1E+3")))
    }

    @Test
    fun floatIsWrittenAsTheValueItHolds() {
        assertEquals("0.10000000149011612", json(0.1f))
        assertEquals("1999.9949951171875", json(1999.995f))
        assertEquals("null", json(Float.NaN))
    }

    @Test
    fun aKeyAndATextKeepTheValue() {
        // The number, as a key or a path part, stringified.
        val rows =
            listOf(
                Triple(9007199254740993L, "9007199254740993", "9007199254740993"),
                Triple(Long.MIN_VALUE, "-9223372036854775808", "-9223372036854775808"),
                Triple(BigInteger("18446744073709551615"), "18446744073709551615", "18446744073709551615"),
                Triple(BigDecimal("1000000000000000.01"), "1000000000000000", "1000000000000000.01"),
                Triple(BigDecimal("9007199254740993.5"), "9007199254740993", "9007199254740993.5"),
                Triple(1e19, "10000000000000000000", "10000000000000000000"),
                Triple(-1e19, "-10000000000000000000", "-10000000000000000000"),
                Triple(1e21, "1e+21", "1e+21"),
                Triple(-2.5, "-3", "-2.5"),
                Triple(1.5e300, "1.5e+300", "1.5e+300"),
                Triple(5.0, "5", "5"),
                Triple(0.1f, "0", "0.1"),
                Triple(Double.POSITIVE_INFINITY, "Infinity", "infinity"),
                Triple(Double.NaN, "", "nan"),
            )
        for ((num, key, text) in rows) {
            assertEquals(key, Struct.strkey(num), num.toString())
            assertEquals(text, Struct.stringify(num), num.toString())
        }
        assertEquals("a.9007199254740993.-3", Struct.pathify(listOf("a", 9007199254740993L, -2.5)))
        val spec =
            mapOf(
                "n" to listOf("`\$FORMAT`", "number", "`id`"),
                "s" to listOf("`\$FORMAT`", "string", "`id`"),
            )
        for (num in listOf<Number>(9007199254740993L, BigInteger("18446744073709551615"), 1e19)) {
            assertEquals(mapOf("n" to num, "s" to Struct.stringify(num)), Struct.transform(mapOf("id" to num), spec))
        }
    }

    @Test
    fun neighbouringIdsStayApart() {
        val big = BigInteger("18446744073709551615")
        val pairs =
            listOf<Pair<Number, Number>>(
                Pair(9007199254740992L, 9007199254740993L),
                Pair(-9007199254740993L, -9007199254740992L),
                Pair(Long.MAX_VALUE, BigInteger("9223372036854775808")),
                Pair(big, big.add(BigInteger.ONE)),
            )
        for ((low, high) in pairs) {
            val queries =
                listOf(high, mutableMapOf("`\$GT`" to low), mutableListOf("`\$RANGE`", mutableMapOf("gt" to low)))
            for (query in queries) {
                val records = mutableListOf(mutableMapOf<String, Any?>("id" to low), mutableMapOf<String, Any?>("id" to high))
                val found = Struct.select(records, mutableMapOf("id" to query))
                assertEquals(1, found.size, query.toString())
                assertEquals(high, Struct.getprop(found[0], "id"))
            }
            assertEquals(high, Struct.slice(high, null, null))
            val ids = mutableListOf(low, high)
            assertEquals<Any?>(ids, Struct.validate(ids, mutableListOf("`\$UNIQUE`")))
        }
        assertEquals(1766995200000L, Struct.slice(1766995200000L, 0, null))
        assertEquals(9.0, Struct.slice(9007199254740993L, 0, 10))
        assertEquals(5000000000L, Struct.slice(5000000000L, 4000000000L, 10000000000L))
        assertEquals(4000000000.0, Struct.slice(5, 4000000000L, null))
        assertEquals(-2147483649.0, Struct.slice(0, null, Int.MIN_VALUE))
    }

    @Test
    fun localeDoesNotChangeTheText() {
        val saved = Locale.getDefault()
        try {
            Locale.setDefault(Locale.GERMANY)
            assertEquals("[0.5,1234567.89,1e+21]", json(listOf(0.5, 1234567.89, 1e21)))
        } finally {
            Locale.setDefault(saved)
        }
    }
}
