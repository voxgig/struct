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
