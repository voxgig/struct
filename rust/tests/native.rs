// A native value is outside the JSON corpus. The library carries it without
// reading it, compares it by reference, and reads it as a function.

use std::rc::Rc;

use voxgig_struct::{
    clone, get_elem, get_path, get_prop, inject, is_func, is_node, jsonify, lookup, merge,
    stringify, transform, type_name, typify, validate, walk, InjectDef, JsonFlags, Value,
    T_FUNCTION, T_SCALAR,
};

struct Transport {
    id: u32,
}

fn transport() -> Value {
    Value::native(Transport { id: 1 })
}

fn func() -> Value {
    Value::func(|_, v, _, _| v.clone())
}

fn map(pairs: &[(&str, Value)]) -> Value {
    Value::map_of(pairs.iter().map(|(k, v)| (k.to_string(), v.clone())))
}

fn key(k: &str) -> Value {
    Value::str(k)
}

#[test]
fn carries_the_value() {
    let rc = Rc::new(Transport { id: 7 });
    let v = Value::Native(rc.clone());
    assert!(v.is_native());
    assert!(std::ptr::eq(v.as_native::<Transport>().unwrap(), &*rc));
    assert_eq!(Some(7), v.as_native::<Transport>().map(|t| t.id));
    assert!(v.as_native::<String>().is_none());
    assert!(Value::str("x").as_native::<Transport>().is_none());
    assert!(!func().is_native());
}

#[test]
fn reads_as_a_function() {
    let v = transport();
    assert!(is_func(&v));
    assert_eq!((T_SCALAR | T_FUNCTION) as i64, typify(&v));
    assert_eq!("function", type_name(typify(&v)));
    assert!(!is_node(&v));
    assert!(v.as_func().is_none());
}

#[test]
fn compares_by_reference() {
    let rc = Rc::new(Transport { id: 1 });
    let v = Value::Native(rc.clone());
    assert_eq!(v, v.clone());
    assert_eq!(v, Value::Native(rc));
    assert_ne!(v, transport());
    assert_ne!(v, Value::Null);
}

#[test]
fn clone_shares_it() {
    let v = transport();
    let copy = clone(&map(&[("t", v.clone())]));
    assert_eq!(v, get_prop(&copy, &key("t"), Value::Noval));
}

#[test]
fn renders_as_a_function() {
    let flat = JsonFlags {
        indent: 0,
        offset: 0,
    };
    let data = map(&[("t", transport())]);
    assert_eq!("{t:<function>}", stringify(&data, None, false));
    assert_eq!("{}", jsonify(&data, Some(&flat)));
    assert_eq!(
        "[null]",
        jsonify(&Value::list(vec![transport()]), Some(&flat))
    );
    assert_eq!("null", jsonify(&transport(), None));
    assert_eq!(key("xnull"), inject(key("x`t`"), &data, None));

    let fdata = map(&[("t", func())]);
    assert_eq!(
        stringify(&fdata, None, false),
        stringify(&data, None, false)
    );
    assert_eq!(jsonify(&fdata, None), jsonify(&data, None));
    assert_eq!(
        inject(key("x`t`"), &fdata, None),
        inject(key("x`t`"), &data, None)
    );
}

#[test]
fn merge_keeps_it() {
    let v = transport();
    let out = merge(
        &Value::list(vec![
            map(&[("t", map(&[("a", Value::from(1))]))]),
            map(&[("t", v.clone())]),
        ]),
        None,
    );
    assert_eq!(v, get_prop(&out, &key("t"), Value::Noval));
}

#[test]
fn validate_takes_it_as_a_function() {
    let data = map(&[("t", transport())]);
    assert!(validate(&data, &map(&[("t", key("`$FUNCTION`"))]), None).is_ok());
    let err = validate(&data, &map(&[("t", key("`$MAP`"))]), None).unwrap_err();
    assert_eq!(
        "Expected field t to be map, but found function: <function>.",
        err.message
    );
}

#[test]
fn debug_hides_the_value() {
    assert_eq!("Native(..)", format!("{:?}", transport()));
}

#[test]
fn walk_and_inject_keep_it_as_a_leaf() {
    let v = transport();
    let mut visits = 0;
    let mut count = |_k: &Value, val: &Value, _p: &Value, _path: &[String]| -> Value {
        visits += 1;
        val.clone()
    };
    let out = walk(map(&[("t", v.clone())]), Some(&mut count), None, None);
    assert_eq!(2, visits);
    assert_eq!(v, get_prop(&out, &key("t"), Value::Noval));

    assert_eq!(v, inject(key("`t`"), &map(&[("t", v.clone())]), None));
    let spec = inject(map(&[("t", v.clone())]), &Value::empty_map(), None);
    assert_eq!(v, get_prop(&spec, &key("t"), Value::Noval));
}

#[test]
fn reads_never_look_inside() {
    let v = transport();
    assert_eq!(Value::Noval, get_prop(&v, &key("id"), Value::Noval));
    assert_eq!(
        v,
        get_elem(&Value::empty_list(), &Value::from(0), v.clone())
    );

    // A one-part path that finds a function is answered without the base.
    let def = InjectDef {
        base: Some("b".to_string()),
        ..Default::default()
    };
    let base = map(&[("t", Value::from(1))]);
    let store = map(&[("t", v.clone()), ("b", base.clone())]);
    assert_eq!(v, get_path(&store, &key("t"), Some(&def)));
    let plain = map(&[("t", Value::from(2)), ("b", base)]);
    assert_eq!(Value::from(1), get_path(&plain, &key("t"), Some(&def)));
}

#[test]
fn transform_cannot_call_it() {
    let apply = map(&[(
        "x",
        Value::list(vec![key("`$APPLY`"), transport(), Value::from(1)]),
    )]);
    let out = transform(&Value::empty_map(), &apply, None).unwrap();
    assert_eq!(Value::Noval, lookup(&out, &key("x")));

    let format = map(&[(
        "x",
        Value::list(vec![key("`$FORMAT`"), transport(), Value::from(1)]),
    )]);
    let err = transform(&Value::empty_map(), &format, None).unwrap_err();
    assert_eq!("$FORMAT: unknown format: <function>.", err.message);
}
