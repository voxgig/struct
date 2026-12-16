package voxgig.struct;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import org.junit.jupiter.api.Test;

// The extremes of a double and the Java number types, which the JSON corpus cannot hold.
class JsonifyNumberTest {

  private static String json(Object val) {
    return Struct.jsonify(val, Map.of("indent", 0));
  }

  @Test
  void doubleIsWrittenAsJsonStringifyWritesIt() {
    Object[][] rows = {
        {53.3498053, "53.3498053"},
        {-53.3498053, "-53.3498053"},
        {1234567.89, "1234567.89"},
        {1999.995, "1999.995"},
        {0.000123456789, "0.000123456789"},
        {1765432109876.5, "1765432109876.5"},
        {0.1234567890123456, "0.1234567890123456"},
        {0.30000000000000004, "0.30000000000000004"},
        {1e15, "1000000000000000"},
        {1e21, "1e+21"},
        {1.5e-7, "1.5e-7"},
        {0.000001, "0.000001"},
        {123e-20, "1.23e-18"},
        {4503599627370495.5, "4503599627370495.5"},
        {9007199254740993.0, "9007199254740992"},
        {1152921504606846976.0, "1152921504606847000"},
        {Double.MIN_VALUE, "5e-324"},
        {Double.MIN_NORMAL, "2.2250738585072014e-308"},
        {Double.MAX_VALUE, "1.7976931348623157e+308"},
        {-Double.MAX_VALUE, "-1.7976931348623157e+308"},
        // The nearest sixteen digits do not read back; the sixteen above do.
        {Math.scalb(1.0, -1017), "7.120236347223045e-307"},
        {-0.0, "0"},
        {Double.NaN, "null"},
        {Double.POSITIVE_INFINITY, "null"},
        {Double.NEGATIVE_INFINITY, "null"},
    };
    for (Object[] row : rows) {
      assertEquals(row[1], json(row[0]), String.valueOf(row[0]));
    }
  }

  @Test
  void integerTypesKeepTheirDigits() {
    assertEquals("1765432109876543210", json(1765432109876543210L));
    assertEquals("9007199254740993", json(9007199254740993L));
    assertEquals("-9223372036854775808", json(Long.MIN_VALUE));
    assertEquals("2147483647", json(Integer.MAX_VALUE));
    assertEquals("-7", json((short) -7));
    assertEquals("5", json((byte) 5));
    assertEquals("123456789012345678901234567890", json(new BigInteger("123456789012345678901234567890")));
    assertEquals("1999.995", json(new BigDecimal("1999.995")));
    assertEquals("1E+3", json(new BigDecimal("1E+3")));
  }

  @Test
  void floatIsWrittenAsTheValueItHolds() {
    assertEquals("0.10000000149011612", json(0.1f));
    assertEquals("1999.9949951171875", json(1999.995f));
    assertEquals("null", json(Float.NaN));
  }

  @Test
  void localeDoesNotChangeTheText() {
    Locale saved = Locale.getDefault();
    try {
      Locale.setDefault(Locale.GERMANY);
      assertEquals("[0.5,1234567.89,1e+21]", json(List.of(0.5, 1234567.89, 1e21)));
    } finally {
      Locale.setDefault(saved);
    }
  }
}
