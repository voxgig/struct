package voxgig.struct;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.IntConsumer;
import java.util.function.LongSupplier;
import java.util.function.Predicate;
import org.junit.jupiter.api.Test;

// Function values are outside the JSON corpus, so these pin them here.
@SuppressWarnings({"unchecked", "rawtypes"})
class FunctionValueTest {

  interface Plain {
    Object call(Object x);
  }

  interface Sink extends Consumer<Object> {}

  static final class Named implements Consumer<Object> {
    @Override
    public void accept(Object x) {}
  }

  static final class Data {}

  private static Map<String, Object> sinkSpec() {
    return Struct.jm("sink", Struct.jt("`$NOF`", Struct.jm("min", 1), "`$FUNCTION`", "`$NIL`"));
  }

  private static List<Object> callbacks() {
    return List.of(
        (Consumer<Object>) x -> {},
        (IntConsumer) x -> {},
        (LongSupplier) () -> 1L,
        (Predicate<Object>) x -> true,
        (BiFunction<Object, Object, Object>) (a, b) -> a,
        (Runnable) () -> {},
        (Callable<Object>) () -> 1,
        (Plain) x -> x,
        (Sink) x -> {},
        new Named(),
        (kotlin.jvm.functions.Function1<Object, Object>) x -> x,
        (scala.Function1<Object, Object>) x -> x,
        new scala.runtime.AbstractFunction0<Object>() {
          @Override
          public Object apply() {
            return 1;
          }
        });
  }

  @Test
  void jvmCallbacksAreFunctions() {
    for (Object f : callbacks()) {
      String name = f.getClass().getName();
      assertTrue(Struct.isfunc(f), name);
      assertEquals(Struct.T_scalar | Struct.T_function, Struct.typify(f), name);
      Map<String, Object> out = (Map<String, Object>) Struct.validate(Struct.jm("sink", f), sinkSpec());
      assertSame(f, out.get("sink"), name);
      assertSame(f, ((Map) Struct.clone(Struct.jm("f", f))).get("f"), name);
    }
  }

  @Test
  void instancesAreNotFunctions() {
    Data data = new Data();
    assertFalse(Struct.isfunc(data));
    assertFalse(Struct.isfunc(Struct.UNDEF));
    assertEquals(Struct.T_node | Struct.T_instance, Struct.typify(data));
    // A value class implementing a functional interface, and a Scala
    // collection, which is a function in Scala, are still instances.
    List<Object> values =
        List.of(java.time.LocalDate.of(2026, 1, 2), new Thread(), scala.collection.immutable.Nil$.MODULE$);
    for (Object v : values) {
      assertFalse(Struct.isfunc(v), v.getClass().getName());
      assertEquals(Struct.T_node | Struct.T_instance, Struct.typify(v), v.getClass().getName());
    }
    IllegalArgumentException err =
        assertThrows(
            IllegalArgumentException.class,
            () -> Struct.validate(Struct.jm("sink", data), sinkSpec()));
    assertTrue(err.getMessage().contains("found instance"), err.getMessage());
  }

  @Test
  void stringifyNamesFunctions() {
    Consumer<Object> f = x -> {};
    assertEquals("<function>", Struct.stringify(f));
    assertEquals("{a:<function>,b:1}", Struct.stringify(Struct.jm("b", 1, "a", f)));
    assertEquals("[<function>,{c:<function>}]", Struct.stringify(Struct.jt(f, Struct.jm("c", f))));
  }

  @Test
  void validateNamesFunctionValuedKey() {
    Map<String, Object> spec = Struct.jm("a", Struct.jt("`$NOF`", Struct.jm("min", 1), sinkSpec(), "`$NIL`"));
    Consumer<Object> f = x -> {};
    IllegalArgumentException err =
        assertThrows(
            IllegalArgumentException.class,
            () -> Struct.validate(Struct.jm("a", Struct.jm("snk", f)), spec));
    assertTrue(err.getMessage().contains("found map: {snk:<function>}"), err.getMessage());
  }
}
