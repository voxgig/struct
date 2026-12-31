// Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
// VERSION: @voxgig/struct 0.1.0
//
// Major utilities — walk, merge, getpath, setpath, and (staged) the
// inject / transform / validate / select machinery. See rs/PLAN.md §8-§11.
//
// `merge` is implemented walk-based to stay close to the canonical; the
// `cur`/`dst` scratch vectors are shared between the before/after closures
// via `Rc<RefCell<…>>` (Rust can't have two FnMut closures both holding a
// `&mut` to the same Vec).

use std::cell::RefCell;
use std::cmp::Ordering;
use std::collections::{BTreeSet, HashMap};
use std::rc::Rc;

use crate::consts::*;
use crate::mini::*;
use crate::ordered_map::OrderedMap;
use crate::value::{is_integer_f64, js_string, js_to_int32, js_to_number, num_to_string, Value};
use crate::StructError;

// ---------------------------------------------------------------------
// callback / function types
// ---------------------------------------------------------------------

/// `WalkApply` — `(key, val, parent, path) -> any`. `key` is `Noval` at the
/// root and a `Str` for every descendant (matches the canonical, where
/// `items` always yields string keys).
pub type WalkClosure<'a> = dyn FnMut(&Value, &Value, &Value, &[String]) -> Value + 'a;

/// `Injector` — `(inj, val, ref, store) -> any`.
pub type NativeFn = crate::value::NativeFn;

/// `Modify` — `(val, key, parent, inj, store)`.
pub type Modify = crate::value::ModifyFn;

pub type Inj = Rc<RefCell<Injection>>;
pub type SVec = Rc<RefCell<Vec<String>>>;

// ---------------------------------------------------------------------
// walk
// ---------------------------------------------------------------------

pub fn walk(
    val: Value,
    before: Option<&mut WalkClosure>,
    after: Option<&mut WalkClosure>,
    maxdepth: Option<i64>,
) -> Value {
    let mut path: Vec<String> = Vec::new();
    walk_impl(
        val,
        before,
        after,
        maxdepth,
        &Value::Noval,
        &Value::Noval,
        &mut path,
    )
}

fn walk_impl(
    val: Value,
    mut before: Option<&mut WalkClosure>,
    mut after: Option<&mut WalkClosure>,
    maxdepth: Option<i64>,
    key: &Value,
    parent: &Value,
    path: &mut Vec<String>,
) -> Value {
    let depth = path.len() as i64;

    let out = match before {
        Some(ref mut f) => f(key, &val, parent, path),
        None => val,
    };

    let md = match maxdepth {
        Some(m) if m >= 0 => m,
        _ => MAXDEPTH,
    };
    if md == 0 || (md > 0 && md <= depth) {
        return out;
    }

    if is_node(&out) {
        let entries = items_vec(&out);
        for (ckey, child) in entries {
            path.push(ckey.clone());
            let res = walk_impl(
                child,
                before.as_deref_mut(),
                after.as_deref_mut(),
                maxdepth,
                &Value::str(ckey.clone()),
                &out,
                path,
            );
            path.pop();
            set_prop(out.clone(), &Value::str(ckey), res);
        }
    }

    match after {
        Some(ref mut f) => f(key, &out, parent, path),
        None => out,
    }
}

// ---------------------------------------------------------------------
// merge
// ---------------------------------------------------------------------

const T_INSTANCE_I: i64 = T_INSTANCE as i64;

pub fn merge(val: &Value, maxdepth: Option<i64>) -> Value {
    let md = match slice(
        Value::Num(maxdepth.unwrap_or(MAXDEPTH) as f64),
        Some(0),
        None,
        false,
    ) {
        Value::Num(n) => n as i64,
        _ => MAXDEPTH,
    };

    let list: Vec<Value> = match val {
        Value::List(l) => l.borrow().clone(),
        other => return other.clone(),
    };

    if list.is_empty() {
        return Value::Noval;
    }
    if list.len() == 1 {
        return list[0].clone();
    }

    let mut out = match &list[0] {
        Value::Noval => Value::empty_map(),
        other => other.clone(),
    };

    for obj in list.iter().skip(1) {
        let obj = obj.clone();
        if !is_node(&obj) {
            out = obj;
            continue;
        }

        let cur: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(vec![out.clone()]));
        let dst: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(vec![out.clone()]));

        let cur_b = cur.clone();
        let dst_b = dst.clone();
        let mut before = move |key: &Value, v: &Value, _parent: &Value, path: &[String]| -> Value {
            let pi = path.len() as i64;
            let mut ret = v.clone();

            if md <= pi {
                let target = cur_b
                    .borrow()
                    .get((pi - 1) as usize)
                    .cloned()
                    .unwrap_or(Value::Noval);
                set_prop(target, key, v.clone());
            } else if !is_node(v) {
                let mut cb = cur_b.borrow_mut();
                grow(&mut cb, pi as usize);
                cb[pi as usize] = v.clone();
            } else {
                let tval = {
                    let d = if pi > 0 {
                        let prev = dst_b
                            .borrow()
                            .get((pi - 1) as usize)
                            .cloned()
                            .unwrap_or(Value::Noval);
                        get_prop(&prev, key, Value::Noval)
                    } else {
                        dst_b
                            .borrow()
                            .get(pi as usize)
                            .cloned()
                            .unwrap_or(Value::Noval)
                    };
                    let mut db = dst_b.borrow_mut();
                    grow(&mut db, pi as usize);
                    db[pi as usize] = d.clone();
                    d
                };
                let mut cb = cur_b.borrow_mut();
                grow(&mut cb, pi as usize);
                if typify(v) == typify(&tval) {
                    cb[pi as usize] = tval;
                } else if (typify(v) & T_INSTANCE_I) == 0 {
                    // Otherwise the override wins: a plain node is copied, taking
                    // nothing from the destination, so no later merge writes into it.
                    cb[pi as usize] = if is_list(v) {
                        Value::empty_list()
                    } else {
                        Value::empty_map()
                    };
                    dst_b.borrow_mut()[pi as usize] = Value::Noval;
                } else {
                    // A class instance is kept as is, so there is nothing to descend.
                    cb[pi as usize] = v.clone();
                    ret = Value::Noval;
                }
            }
            ret
        };

        let cur_a = cur.clone();
        let mut after = move |key: &Value, _v: &Value, parent: &Value, path: &[String]| -> Value {
            let ci = path.len() as i64;
            let (target, value) = {
                let cb = cur_a.borrow();
                (
                    cb.get((ci - 1) as usize).cloned().unwrap_or(Value::Noval),
                    cb.get(ci as usize).cloned().unwrap_or(Value::Noval),
                )
            };
            set_prop(target, key, value.clone());
            // walk writes this back into the override, so below the root it is
            // the override's own child, leaving the override unchanged.
            if ci == 0 {
                value
            } else {
                lookup(parent, key)
            }
        };

        out = walk(obj, Some(&mut before), Some(&mut after), maxdepth);
    }

    if md == 0 {
        let last = get_elem(&Value::list(list.clone()), &Value::Num(-1.0), Value::Noval);
        out = match &last {
            Value::List(_) => Value::empty_list(),
            Value::Map(_) => Value::empty_map(),
            other => other.clone(),
        };
    }

    out
}

fn grow(v: &mut Vec<Value>, idx: usize) {
    while v.len() <= idx {
        v.push(Value::Noval);
    }
}

// ---------------------------------------------------------------------
// Injection state
// ---------------------------------------------------------------------

pub struct Injection {
    pub mode: i64,
    pub full: bool,
    pub key_i: i64,
    pub keys: SVec,
    pub key: String,
    pub val: Value,
    pub parent: Value,
    pub path: Vec<String>,
    pub nodes: Vec<Value>,
    pub handler: NativeFn,
    pub errs: Value, // Value::List
    pub meta: Value, // Value::Map
    pub dparent: Value,
    pub dpath: Vec<String>,
    pub base: Option<String>,
    pub modify: Option<Modify>,
    pub extra: Option<Value>,
    pub prior: Option<Inj>,
    pub named: bool, // Current map node names keys of its own (not $ commands).
}

/// Public `injdef` argument — the subset of `Partial<Injection>` callers set.
#[derive(Default, Clone)]
pub struct InjectDef {
    pub base: Option<String>,
    pub errs: Option<Value>,
    pub meta: Option<Value>,
    pub modify: Option<Modify>,
    pub handler: Option<NativeFn>,
    pub extra: Option<Value>,
    pub dparent: Option<Value>,
    pub dpath: Option<Vec<String>>,
    pub key: Option<Value>,
}

impl Injection {
    /// Build a (mostly-empty) injection carrying just the fields the public
    /// `getpath` / `setpath` read from an `injdef`.
    pub fn from_def(def: Option<&InjectDef>) -> Inj {
        let inj = Injection {
            mode: M_VAL,
            full: false,
            key_i: 0,
            keys: Rc::new(RefCell::new(vec![S_DTOP.to_string()])),
            key: S_DTOP.to_string(),
            val: Value::Noval,
            parent: Value::Noval,
            path: vec![S_DTOP.to_string()],
            nodes: vec![Value::Noval],
            handler: inject_handler_fn(),
            errs: Value::empty_list(),
            meta: Value::empty_map(),
            dparent: Value::Noval,
            dpath: vec![S_DTOP.to_string()],
            base: None,
            modify: None,
            extra: None,
            prior: None,
            named: false,
        };
        let inj = Rc::new(RefCell::new(inj));
        if let Some(d) = def {
            let mut b = inj.borrow_mut();
            if let Some(x) = &d.base {
                b.base = Some(x.clone());
            }
            if let Some(x) = &d.errs {
                b.errs = x.clone();
            }
            if let Some(x) = &d.meta {
                b.meta = x.clone();
            }
            if let Some(x) = &d.modify {
                b.modify = Some(x.clone());
            }
            if let Some(x) = &d.handler {
                b.handler = x.clone();
            }
            if let Some(x) = &d.extra {
                b.extra = Some(x.clone());
            }
            if let Some(x) = &d.dparent {
                b.dparent = x.clone();
            }
            if let Some(x) = &d.dpath {
                b.dpath = x.clone();
            }
            if let Some(x) = &d.key {
                b.key = str_key(x.clone());
            }
        }
        inj
    }

    fn has_handler(def: Option<&InjectDef>) -> bool {
        def.map(|d| d.handler.is_some()).unwrap_or(false)
    }

    /// Fresh root injection: `val` wrapped in the virtual parent holder.
    pub fn root(val: Value, parent: Value) -> Inj {
        let parent_clone = parent.clone();
        Rc::new(RefCell::new(Injection {
            mode: M_VAL,
            full: false,
            key_i: 0,
            keys: Rc::new(RefCell::new(vec![S_DTOP.to_string()])),
            key: S_DTOP.to_string(),
            val,
            parent,
            path: vec![S_DTOP.to_string()],
            nodes: vec![parent_clone],
            handler: inject_handler_fn(),
            errs: Value::empty_list(),
            meta: Value::empty_map(),
            dparent: Value::Noval,
            dpath: vec![S_DTOP.to_string()],
            base: Some(S_DTOP.to_string()),
            modify: None,
            extra: None,
            prior: None,
            named: false,
        }))
    }

    pub fn descend(this: &Inj) {
        // meta.__d++
        {
            let b = this.borrow();
            if let Value::Map(m) = &b.meta {
                let cur = m
                    .borrow()
                    .get("__d")
                    .and_then(|v| v.as_num())
                    .unwrap_or(0.0);
                m.borrow_mut()
                    .insert("__d".to_string(), Value::Num(cur + 1.0));
            }
        }
        let (parentkey, has_dparent, dpath_len, last_part) = {
            let b = this.borrow();
            let parentkey = if b.path.len() >= 2 {
                Some(b.path[b.path.len() - 2].clone())
            } else {
                None
            };
            (
                parentkey,
                !b.dparent.is_noval(),
                b.dpath.len(),
                b.dpath.last().cloned(),
            )
        };

        if !has_dparent {
            if dpath_len > 1 {
                if let Some(pk) = parentkey {
                    this.borrow_mut().dpath.push(pk);
                }
            }
        } else if let Some(pk) = parentkey {
            let newdparent = {
                let b = this.borrow();
                get_prop(&b.dparent, &Value::str(pk.clone()), Value::Noval)
            };
            let mut b = this.borrow_mut();
            b.dparent = newdparent;
            if last_part.as_deref() == Some(format!("$:{pk}").as_str()) {
                let n = b.dpath.len();
                b.dpath.truncate(n.saturating_sub(1));
            } else {
                b.dpath.push(pk);
            }
        }
    }

    pub fn child(this: &Inj, key_i: i64, keys: SVec) -> Inj {
        let (
            key,
            parent_val,
            cval,
            path,
            nodes,
            mode,
            handler,
            modify,
            base,
            meta,
            errs,
            dpath,
            dparent,
        ) = {
            let b = this.borrow();
            let key = str_key(
                keys.borrow()
                    .get(key_i.max(0) as usize)
                    .cloned()
                    .map(Value::Str)
                    .unwrap_or(Value::Noval),
            );
            let parent_val = b.val.clone();
            let cval = get_prop(&parent_val, &Value::str(key.clone()), Value::Noval);
            let mut path = b.path.clone();
            path.push(key.clone());
            let mut nodes = b.nodes.clone();
            nodes.push(parent_val.clone());
            (
                key,
                parent_val,
                cval,
                path,
                nodes,
                b.mode,
                b.handler.clone(),
                b.modify.clone(),
                b.base.clone(),
                b.meta.clone(),
                b.errs.clone(),
                b.dpath.clone(),
                b.dparent.clone(),
            )
        };
        Rc::new(RefCell::new(Injection {
            mode,
            full: false,
            key_i,
            keys,
            key,
            val: cval,
            parent: parent_val,
            path,
            nodes,
            handler,
            errs,
            meta,
            dparent,
            dpath,
            base,
            modify,
            extra: None,
            prior: Some(Rc::clone(this)),
            named: false,
        }))
    }

    pub fn setval(this: &Inj, val: Value, ancestor: Option<i64>) -> Value {
        let anc = ancestor.unwrap_or(0);
        if anc < 2 {
            let (parent, key) = {
                let b = this.borrow();
                (b.parent.clone(), b.key.clone())
            };
            // A list keeps the removed slot as a hole until inject's loop ends.
            if val.is_noval() && is_list(&parent) {
                set_prop(parent, &Value::str(key), Value::skip())
            } else if val.is_noval() {
                let np = del_prop(parent, &Value::str(key));
                this.borrow_mut().parent = np.clone();
                np
            } else {
                set_prop(parent, &Value::str(key), val)
            }
        } else {
            let (aval, akey) = {
                let b = this.borrow();
                let n = b.nodes.len() as i64;
                let aval = if n - anc >= 0 {
                    b.nodes[(n - anc) as usize].clone()
                } else {
                    Value::Noval
                };
                let pn = b.path.len() as i64;
                let akey = if pn - anc >= 0 {
                    b.path[(pn - anc) as usize].clone()
                } else {
                    String::new()
                };
                (aval, akey)
            };
            if val.is_noval() {
                del_prop(aval, &Value::str(akey))
            } else {
                set_prop(aval, &Value::str(akey), val)
            }
        }
    }
}

// ---------------------------------------------------------------------
// getpath
// ---------------------------------------------------------------------

pub fn get_path(store: &Value, path: &Value, injdef: Option<&InjectDef>) -> Value {
    let inj: Option<Inj> = injdef.map(|_| Injection::from_def(injdef));
    get_path_inj(store, path, inj.as_ref())
}

/// Internal `getpath` working against a full `Inj` (used by the inject
/// machinery and by the public `get_path` wrapper).
pub fn get_path_inj(store: &Value, path: &Value, injdef: Option<&Inj>) -> Value {
    let mut parts: Vec<String> = match path {
        Value::List(l) => {
            let mut parts = Vec::new();
            for part in l.borrow().iter() {
                match part {
                    Value::Num(n) => parts.push(num_to_string(*n)),
                    Value::Str(s) => parts.push(s.clone()),
                    _ => return Value::Noval,
                }
            }
            parts
        }
        Value::Str(s) => s.split('.').map(|p| p.to_string()).collect(),
        Value::Num(n) => vec![num_to_string(*n)],
        _ => return Value::Noval,
    };

    // A condensed store answers a path with the value of the node it was built
    // from, touching only the nodes on the path. A base changes what the walk
    // below starts from, so a read with one expands the store instead.
    let expanded = if is_condensed(store) {
        if injdef.map(|i| i.borrow().base.is_none()).unwrap_or(true) {
            let partlist = Value::list(parts.iter().cloned().map(Value::Str).collect());
            let found = condense_resolve(store, condense_root(store), &partlist);
            let val = condense_materialise(store, found);
            // Group A: an ordinary getpath reads a stored null as absent.
            return if val.is_nullish() { Value::Noval } else { val };
        }
        Some(expand(store))
    } else {
        None
    };
    let store = expanded.as_ref().unwrap_or(store);

    let base = injdef.and_then(|i| i.borrow().base.clone());
    let src = match &base {
        Some(b) => get_prop(store, &Value::str(b.clone()), store.clone()),
        None => store.clone(),
    };
    let numparts = parts.len();
    let dparent = injdef
        .map(|i| i.borrow().dparent.clone())
        .unwrap_or(Value::Noval);

    let mut val = store.clone();

    let path_nullish = matches!(path, Value::Noval | Value::Null);
    if path_nullish
        || matches!(store, Value::Noval | Value::Null)
        || (numparts == 1 && parts[0].is_empty())
    {
        val = src.clone();
    } else if numparts > 0 {
        if numparts == 1 {
            val = get_prop(store, &Value::str(parts[0].clone()), Value::Noval);
        }

        if !is_func(&val) {
            val = src.clone();

            // meta path prefix:  "name$=..."  /  "name$~..."
            if let Some(inj) = injdef {
                let meta = inj.borrow().meta.clone();
                let first = parts[0].clone();
                if let Some(caps) = R_META_PATH.captures(&first) {
                    if !meta.is_noval() {
                        val = get_prop(&meta, &Value::str(caps[1].to_string()), Value::Noval);
                        parts[0] = caps[3].to_string();
                    }
                }
            }

            let dpath: Vec<String> = injdef.map(|i| i.borrow().dpath.clone()).unwrap_or_default();

            let mut p_i = 0usize;
            while !val.is_noval() && p_i < numparts {
                let mut part = parts[p_i].clone();

                if let Some(inj) = injdef {
                    if part == S_DKEY {
                        part = inj.borrow().key.clone();
                    } else if let Some(rest) = part.strip_prefix("$GET:") {
                        part = js_string(&get_path_inj(&src, &Value::str(drop_last(rest)), None));
                    } else if let Some(rest) = part.strip_prefix("$REF:") {
                        let spec = get_prop(store, &Value::str(S_DSPEC), Value::Noval);
                        part = js_string(&get_path_inj(&spec, &Value::str(drop_last(rest)), None));
                    } else if let Some(rest) = part.strip_prefix("$META:") {
                        let meta = inj.borrow().meta.clone();
                        part = js_string(&get_path_inj(&meta, &Value::str(drop_last(rest)), None));
                    }
                }

                // str::replace allocates a fresh String even with no match, so
                // skip it for the common no-`$$` segment.
                if part.contains("$$") {
                    part = part.replace("$$", "$");
                }

                if part.is_empty() {
                    let mut ascends = 0i64;
                    while parts.get(1 + p_i).map(|s| s.is_empty()).unwrap_or(false) {
                        ascends += 1;
                        p_i += 1;
                    }

                    if injdef.is_some() && ascends > 0 {
                        if p_i == parts.len() - 1 {
                            ascends -= 1;
                        }
                        if ascends == 0 {
                            val = dparent.clone();
                        } else {
                            let head = slice(
                                Value::list(dpath.iter().cloned().map(Value::Str).collect()),
                                Some(-ascends),
                                None,
                                false,
                            );
                            let mut fullpath: Vec<String> = match &head {
                                Value::List(l) => l
                                    .borrow()
                                    .iter()
                                    .map(|x| x.as_str().map(|s| s.to_string()).unwrap_or_default())
                                    .collect(),
                                _ => Vec::new(),
                            };
                            fullpath.extend_from_slice(&parts[p_i + 1..]);
                            if ascends <= dpath.len() as i64 {
                                val = get_path_inj(
                                    store,
                                    &Value::list(fullpath.into_iter().map(Value::Str).collect()),
                                    None,
                                );
                            } else {
                                val = Value::Noval;
                            }
                            break;
                        }
                    } else {
                        val = dparent.clone();
                    }
                } else {
                    val = get_prop(&val, &Value::str(part), Value::Noval);
                }

                p_i += 1;
            }
        }
    }

    if let Some(inj) = injdef {
        let handler = inj.borrow().handler.clone();
        let r = pathify(path, None, None);
        val = handler(inj, &val, &r, store);
    }

    val
}

fn drop_last(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    if chars.is_empty() {
        String::new()
    } else {
        chars[..chars.len() - 1].iter().collect()
    }
}

// ---------------------------------------------------------------------
// setpath
// ---------------------------------------------------------------------

pub fn set_path(store: &Value, path: &Value, val: Value, injdef: Option<&InjectDef>) -> Value {
    // Same contract as set_prop and del_prop: a condensed store is immutable.
    if is_condensed(store) {
        panic!("{CONDENSE_IMMUTABLE}");
    }

    // Keep parts as Values so a numeric part (only possible when `path` is an
    // array) makes its parent a list, while a string part makes a map.
    let parts: Vec<Value> = match path {
        Value::List(l) => l.borrow().clone(),
        Value::Str(s) => s.split('.').map(Value::str).collect(),
        Value::Num(n) => vec![Value::Num(*n)],
        _ => return Value::Noval,
    };
    if parts.is_empty() {
        return Value::Noval;
    }

    let base = injdef.and_then(|d| d.base.clone());
    let numparts = parts.len();
    let mut parent = match &base {
        Some(b) => get_prop(store, &Value::str(b.clone()), store.clone()),
        None => store.clone(),
    };

    for p_i in 0..numparts - 1 {
        let part_key = parts[p_i].clone();
        let next_parent = get_prop(&parent, &part_key, Value::Noval);
        let next_parent = if !is_node(&next_parent) {
            let next_is_num = parts
                .get(p_i + 1)
                .map(|p| typify(p) & (T_NUMBER as i64) != 0)
                .unwrap_or(false);
            let np = if next_is_num {
                Value::empty_list()
            } else {
                Value::empty_map()
            };
            set_prop(parent.clone(), &part_key, np.clone());
            np
        } else {
            next_parent
        };
        parent = next_parent;
    }

    let last = parts[numparts - 1].clone();
    if val.is_delete() {
        del_prop(parent.clone(), &last);
    } else {
        set_prop(parent.clone(), &last, val);
    }

    parent
}

/// Default inject handler (`_injecthandler`): if the value is a `$NAME`
/// command function, call it; otherwise, in `val` mode for a full-string
/// injection, write the value back into the parent.
pub fn inject_handler_fn() -> NativeFn {
    Rc::new(inject_handler)
}

fn inject_handler(inj: &Inj, val: &Value, r: &str, store: &Value) -> Value {
    let iscmd = is_func(val) && (r.is_empty() || r.starts_with('$'));
    if iscmd {
        if let Value::Func(f) = val {
            return f(inj, val, r, store);
        }
    }
    let (mode, full) = {
        let b = inj.borrow();
        (b.mode, b.full)
    };
    if mode == M_VAL && full {
        Injection::setval(inj, val.clone(), None);
    }
    val.clone()
}

/// `_injectstr` — substitute `` `path` `` references inside a string.
fn injectstr(val: &str, store: &Value, inj: Option<&Inj>) -> Value {
    if val.is_empty() {
        return Value::str("");
    }

    if let Some(caps) = R_INJECTION_FULL.captures(val) {
        if let Some(i) = inj {
            i.borrow_mut().full = true;
        }
        let mut pathref = caps[1].to_string();
        if pathref.chars().count() > 3 {
            pathref = pathref.replace("$BT", S_BT).replace("$DS", S_DS);
        }
        return get_path_inj(store, &Value::str(pathref), inj);
    }

    // partial injection: replace each `ref` occurrence
    let out_str = R_INJECTION_PARTIAL
        .replace_all(val, |caps: &crate::re::Captures<'_>| -> String {
            let mut r = caps[1].to_string();
            if r.chars().count() > 3 {
                r = r.replace("$BT", S_BT).replace("$DS", S_DS);
            }
            if let Some(i) = inj {
                i.borrow_mut().full = false;
            }
            let found = get_path_inj(store, &Value::str(r), inj);
            match &found {
                Value::Noval => String::new(),
                Value::Str(s) => s.clone(),
                other => jsonify(
                    other,
                    Some(&JsonFlags {
                        indent: 0,
                        offset: 0,
                    }),
                ),
            }
        })
        .to_string();

    if let Some(i) = inj {
        let handler = {
            i.borrow_mut().full = true;
            i.borrow().handler.clone()
        };
        return handler(i, &Value::str(out_str), val, store);
    }
    Value::str(out_str)
}

pub fn inject(val: Value, store: &Value, injdef: Option<&InjectDef>) -> Value {
    let inj = make_root_injection(val.clone(), store, injdef);
    inject_inj(val, store, &inj)
}

/// Build the root injection for a top-level `inject` (mirrors the TS setup
/// block when `injdef.mode == null`).
fn make_root_injection(val: Value, store: &Value, injdef: Option<&InjectDef>) -> Inj {
    let mut top = OrderedMap::new();
    top.insert(S_DTOP.to_string(), val.clone());
    let inj = Injection::root(val, Value::map(top));
    {
        let mut b = inj.borrow_mut();
        b.dparent = store.clone();
        let store_errs = get_prop(store, &Value::str(S_DERRS), Value::Noval);
        if !store_errs.is_noval() {
            b.errs = store_errs;
        }
        if let Value::Map(m) = &b.meta {
            m.borrow_mut().insert("__d".to_string(), Value::Num(0.0));
        }
        if let Some(d) = injdef {
            if let Some(x) = &d.modify {
                b.modify = Some(x.clone());
            }
            if let Some(x) = &d.extra {
                b.extra = Some(x.clone());
            }
            if let Some(x) = &d.meta {
                b.meta = x.clone();
            }
            if let Some(x) = &d.handler {
                b.handler = x.clone();
            }
        }
    }
    inj
}

/// Recursive `inject` working against an existing injection.
// `nk_i` is re-read after every child phase to match the canonical loop
// (an injector in the M_VAL phase, e.g. $REF, may change `key_i`).
#[allow(unused_assignments)]
fn inject_inj(mut val: Value, store: &Value, inj: &Inj) -> Value {
    Injection::descend(inj);

    inj.borrow_mut().named = false;

    if is_node(&val) {
        // node keys: sorted, then command keys last (for maps).
        let nodekeys: SVec = {
            let ks = keysof_vec(&val);
            if is_map(&val) {
                let (mut plain, dollar): (Vec<String>, Vec<String>) =
                    ks.into_iter().partition(|k| !k.contains("`$"));
                inj.borrow_mut().named = !plain.is_empty();
                plain.extend(dollar);
                Rc::new(RefCell::new(plain))
            } else {
                Rc::new(RefCell::new(ks))
            }
        };

        let mut nk_i: i64 = 0;
        loop {
            if nk_i < 0 {
                nk_i += 1;
                continue;
            }
            if nk_i as usize >= nodekeys.borrow().len() {
                break;
            }

            let childinj = Injection::child(inj, nk_i, nodekeys.clone());
            let nodekey = childinj.borrow().key.clone();
            childinj.borrow_mut().mode = M_KEYPRE;

            let prekey = injectstr(&nodekey, store, Some(&childinj));
            nk_i = childinj.borrow().key_i;
            // (keys may have been replaced by an injector — `nodekeys` itself
            // is the shared Rc, so re-reading is implicit.)

            if !prekey.is_noval() {
                let cval = get_prop(&val, &prekey, Value::Noval);
                {
                    let mut b = childinj.borrow_mut();
                    b.val = cval.clone();
                    b.mode = M_VAL;
                }
                inject_inj(cval, store, &childinj);
                nk_i = childinj.borrow().key_i;

                childinj.borrow_mut().mode = M_KEYPOST;
                injectstr(&nodekey, store, Some(&childinj));
                nk_i = childinj.borrow().key_i;
            }

            nk_i += 1;
        }

        if let Value::List(l) = &val {
            l.borrow_mut().retain(|v| !v.is_skip());
        }
    } else if let Value::Str(s) = val.clone() {
        inj.borrow_mut().mode = M_VAL;
        let r = injectstr(&s, store, Some(inj));
        val = r.clone();
        if !val.is_skip() {
            Injection::setval(inj, val.clone(), None);
        }
    }

    // custom modification
    let modify = inj.borrow().modify.clone();
    if let Some(m) = modify {
        if !val.is_skip() {
            let (mkey, mparent) = {
                let b = inj.borrow();
                (b.key.clone(), b.parent.clone())
            };
            let mval = match get_prop(&mparent, &Value::str(mkey.clone()), Value::Noval) {
                hole if hole.is_skip() => Value::Noval,
                mval => mval,
            };
            m(&mval, &Value::str(mkey), &mparent, inj, store);
        }
    }

    inj.borrow_mut().val = val;
    let parent = inj.borrow().parent.clone();
    // Read back the root via raw lookup (canonical TS `_lookup(inj.parent,
    // S_DTOP)`) so a null result is preserved, not dropped by Group A.
    lookup(&parent, &Value::str(S_DTOP))
}

// ---- transform commands ----------------------------------------------

const T_ANY_I: i64 = T_ANY as i64;

fn errs_push(inj: &Inj, msg: String) {
    let errs = inj.borrow().errs.clone();
    if let Value::List(l) = &errs {
        l.borrow_mut().push(Value::Str(msg));
    }
}

fn placement_str(mode: i64) -> &'static str {
    match mode {
        M_VAL => "value",
        M_KEYPRE | M_KEYPOST => "key",
        _ => "",
    }
}

pub fn check_placement(modes: i64, ijname: &str, parent_types: i64, inj: &Inj) -> bool {
    let (mode, parent) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone())
    };
    if modes & mode == 0 {
        let expected: Vec<&str> = [M_KEYPRE, M_KEYPOST, M_VAL]
            .iter()
            .filter(|m| modes & **m != 0)
            .map(|m| placement_str(*m))
            .collect();
        errs_push(
            inj,
            format!(
                "${ijname}: invalid placement as {}, expected: {}.",
                placement_str(mode),
                expected.join(",")
            ),
        );
        return false;
    }
    if !is_empty(&Value::Num(parent_types as f64)) {
        let ptype = typify(&parent);
        if parent_types & ptype == 0 {
            errs_push(
                inj,
                format!(
                    "${ijname}: invalid placement in parent {}, expected: {}.",
                    type_name(ptype),
                    type_name(parent_types)
                ),
            );
            return false;
        }
    }
    true
}

pub fn injector_args(arg_types: &[i64], args: &[Value]) -> Vec<Value> {
    let mut found: Vec<Value> = Vec::with_capacity(1 + arg_types.len());
    found.push(Value::Noval);
    for (i, at) in arg_types.iter().enumerate() {
        let arg = args.get(i).cloned().unwrap_or(Value::Noval);
        let argtype = typify(&arg);
        if at & argtype == 0 {
            found[0] = Value::str(format!(
                "invalid argument: {} ({} at position {}) is not of type: {}.",
                stringify(&arg, Some(22), false),
                type_name(argtype),
                1 + i,
                type_name(*at)
            ));
            return found;
        }
        found.push(arg);
    }
    found
}

pub fn inject_child(child: Value, store: &Value, inj: &Inj) -> Inj {
    let prior = inj.borrow().prior.clone();
    let cinj: Inj = match prior {
        None => Rc::clone(inj),
        Some(p) => {
            let pprior = p.borrow().prior.clone();
            match pprior {
                Some(pp) => {
                    let (pki, pkeys, pkey) = {
                        let b = p.borrow();
                        (b.key_i, b.keys.clone(), b.key.clone())
                    };
                    let c = Injection::child(&pp, pki, pkeys);
                    c.borrow_mut().val = child.clone();
                    let cparent = c.borrow().parent.clone();
                    set_prop(cparent, &Value::str(pkey), child.clone());
                    c
                }
                None => {
                    let (ki, keys, key) = {
                        let b = inj.borrow();
                        (b.key_i, b.keys.clone(), b.key.clone())
                    };
                    let c = Injection::child(&p, ki, keys);
                    c.borrow_mut().val = child.clone();
                    let cparent = c.borrow().parent.clone();
                    set_prop(cparent, &Value::str(key), child.clone());
                    c
                }
            }
        }
    };
    let _ = inject_inj(child, store, &cinj);
    cinj
}

const FORMATTER_NAMES: [&str; 7] = [
    "identity", "upper", "lower", "string", "number", "integer", "concat",
];

fn apply_formatter(name: &str, k: &Value, v: &Value) -> Value {
    match name {
        "identity" => v.clone(),
        "upper" => {
            if is_node(v) {
                v.clone()
            } else {
                Value::str(js_string(v).to_uppercase())
            }
        }
        "lower" => {
            if is_node(v) {
                v.clone()
            } else {
                Value::str(js_string(v).to_lowercase())
            }
        }
        "string" => {
            if is_node(v) {
                v.clone()
            } else {
                Value::str(js_string(v))
            }
        }
        "number" => {
            if is_node(v) {
                v.clone()
            } else {
                let n = js_to_number(v);
                Value::Num(if n.is_nan() { 0.0 } else { n })
            }
        }
        "integer" => {
            if is_node(v) {
                v.clone()
            } else {
                let n = js_to_number(v);
                let n = if n.is_nan() { 0.0 } else { n };
                Value::Num(js_to_int32(n) as f64)
            }
        }
        "concat" => {
            if k.is_noval() && is_list(v) {
                Value::str(
                    items_vec(v)
                        .iter()
                        .map(|(_, n)| {
                            if is_node(n) {
                                String::new()
                            } else {
                                js_string(n)
                            }
                        })
                        .collect::<Vec<_>>()
                        .join(""),
                )
            } else {
                v.clone()
            }
        }
        _ => v.clone(),
    }
}

// `$FORMAT` — render a templated value through a named (or supplied) formatter.
fn transform_format(inj: &Inj, _val: &Value, _r: &str, store: &Value) -> Value {
    inj.borrow().keys.borrow_mut().truncate(1);
    if inj.borrow().mode != M_VAL {
        return Value::Noval;
    }
    let (parent, path, nodes) = {
        let b = inj.borrow();
        (b.parent.clone(), b.path.clone(), b.nodes.clone())
    };
    let name = lookup(&parent, &Value::Num(1.0));
    let child = lookup(&parent, &Value::Num(2.0));
    let tkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let nlen = nodes.len();
    let target = if nlen >= 2 {
        nodes[nlen - 2].clone()
    } else if nlen >= 1 {
        nodes[nlen - 1].clone()
    } else {
        Value::Noval
    };

    let cinj = inject_child(child, store, inj);
    let resolved = cinj.borrow().val.clone();

    let fname: Option<String> = name
        .as_str()
        .filter(|n| FORMATTER_NAMES.contains(n))
        .map(|s| s.to_string());
    // Not `is_func`: a native reads as a function, but cannot format anything.
    if fname.is_none() && !matches!(name, Value::Func(_)) {
        errs_push(
            inj,
            format!(
                "$FORMAT: unknown format: {}.",
                stringify(&name, None, false)
            ),
        );
        return Value::Noval;
    }

    let out = if let Some(fn_name) = &fname {
        let mut fmt = |k: &Value, v: &Value, _p: &Value, _t: &[String]| -> Value {
            apply_formatter(fn_name, k, v)
        };
        walk(resolved, Some(&mut fmt), None, None)
    } else if let Value::Func(f) = &name {
        let f = f.clone();
        let mut fmt =
            |_k: &Value, v: &Value, _p: &Value, _t: &[String]| -> Value { f(inj, v, "", store) };
        walk(resolved, Some(&mut fmt), None, None)
    } else {
        resolved
    };

    set_prop(target, &Value::str(tkey), out.clone());
    out
}

// `$APPLY` — call a function (from the spec args) on the resolved child.
fn transform_apply(inj: &Inj, _val: &Value, _r: &str, store: &Value) -> Value {
    if !check_placement(M_VAL, "APPLY", T_LIST as i64, inj) {
        return Value::Noval;
    }
    let (parent, path, nodes) = {
        let b = inj.borrow();
        (b.parent.clone(), b.path.clone(), b.nodes.clone())
    };
    let args: Vec<Value> = slice(parent.clone(), Some(1), None, false)
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let ia = injector_args(&[T_FUNCTION as i64, T_ANY as i64], &args);
    if let Value::Str(e) = &ia[0] {
        errs_push(inj, format!("$APPLY: {e}"));
        return Value::Noval;
    }
    let apply = ia.get(1).cloned().unwrap_or(Value::Noval);
    let child = ia.get(2).cloned().unwrap_or(Value::Noval);
    let tkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let nlen = nodes.len();
    let target = if nlen >= 2 {
        nodes[nlen - 2].clone()
    } else if nlen >= 1 {
        nodes[nlen - 1].clone()
    } else {
        Value::Noval
    };
    let cinj = inject_child(child, store, inj);
    let resolved = cinj.borrow().val.clone();
    // The corpus only exercises the error paths; if `apply` is a callable, do
    // a best-effort call (the canonical passes (resolved, store, cinj)). A
    // native passes the type check but cannot be called, so it gives nothing.
    let out = if let Value::Func(f) = &apply {
        f(&cinj, &resolved, "", store)
    } else {
        Value::Noval
    };
    set_prop(target, &Value::str(tkey), out.clone());
    out
}

fn transform_delete(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    Injection::setval(inj, Value::Noval, None);
    Value::Noval
}

fn transform_copy(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    if !check_placement(M_VAL, "COPY", T_ANY_I, inj) {
        return Value::Noval;
    }
    let (dparent, key) = {
        let b = inj.borrow();
        (b.dparent.clone(), b.key.clone())
    };
    // Group B: preserve a stored null (canonical `_lookup(inj.dparent, inj.key)`).
    let out = lookup(&dparent, &Value::str(key));
    Injection::setval(inj, out.clone(), None);
    out
}

fn transform_key(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, parent, dparent, anno_key) = {
        let b = inj.borrow();
        let anno_key = b.path.get(b.path.len().saturating_sub(2)).cloned();
        (b.mode, b.parent.clone(), b.dparent.clone(), anno_key)
    };
    if mode != M_VAL {
        return Value::Noval;
    }
    // Literal presence of the $KEY meta (canonical `_lookup(parent, S_BKEY)`):
    // a null keyspec still counts as declared, so use the raw lookup.
    let keyspec = lookup(&parent, &Value::str(S_BKEY));
    if !keyspec.is_noval() {
        del_prop(parent.clone(), &Value::str(S_BKEY));
        return get_prop(&dparent, &keyspec, Value::Noval);
    }
    let anno = get_prop(&parent, &Value::str(S_BANNO), Value::Noval);
    get_prop(
        &anno,
        &Value::str(S_KEY),
        anno_key.map(Value::Str).unwrap_or(Value::Noval),
    )
}

fn transform_anno(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let parent = inj.borrow().parent.clone();
    del_prop(parent, &Value::str(S_BANNO));
    Value::Noval
}

fn transform_merge(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, key, parent) = {
        let b = inj.borrow();
        (b.mode, b.key.clone(), b.parent.clone())
    };
    let mut out = Value::Noval;
    if mode == M_KEYPRE {
        out = Value::str(key);
    } else if mode == M_KEYPOST {
        out = Value::str(key.clone());
        let mut args = get_prop(&parent, &Value::str(key.clone()), Value::Noval);
        if !is_list(&args) {
            args = Value::list(vec![args]);
        }
        Injection::setval(inj, Value::Noval, None); // remove $MERGE key from parent
        let args_vec: Vec<Value> = args
            .as_list()
            .map(|l| l.borrow().clone())
            .unwrap_or_default();
        let mut mergelist: Vec<Value> = vec![parent.clone()];
        mergelist.extend(args_vec);
        mergelist.push(clone(&parent));
        merge(&Value::list(mergelist), Some(1));
    }
    out
}

fn slice_str_vec(v: &[String], start: Option<i64>, end: Option<i64>) -> Vec<String> {
    match slice(path_value(v), start, end, false) {
        Value::List(l) => l
            .borrow()
            .iter()
            .map(|x| x.as_str().map(|s| s.to_string()).unwrap_or_default())
            .collect(),
        _ => Vec::new(),
    }
}

// `$REF` — reference the original spec (enables recursive transforms).
fn transform_ref(inj: &Inj, _val: &Value, _r: &str, store: &Value) -> Value {
    let (mode, parent, path) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.path.clone())
    };
    if mode != M_VAL {
        return Value::Noval;
    }
    // Group B raw read of the ref arg (canonical `_lookup(inj.parent, 1)`).
    let refpath = lookup(&parent, &Value::Num(1.0));
    {
        let keylen = inj.borrow().keys.borrow().len() as i64;
        inj.borrow_mut().key_i = keylen;
    }
    let spec = {
        let sf = get_prop(store, &Value::str(S_DSPEC), Value::Noval);
        match &sf {
            Value::Func(f) => f(inj, &Value::Noval, "", store),
            _ => Value::Noval,
        }
    };
    // A relative path starts at the node holding this slot, so .x is a sibling.
    let dpath = slice_str_vec(&path, Some(1), Some(-2));
    let dparent_for_ref = get_path_inj(&spec, &path_value(&dpath), None);
    let ref_def = InjectDef {
        dpath: Some(dpath.clone()),
        dparent: Some(dparent_for_ref),
        ..Default::default()
    };
    let mut refval = get_path(&spec, &refpath, Some(&ref_def));

    // A chain of references that comes back to a path it has named names nothing.
    let mut seen = vec![refpath.clone()];
    let mut next = refval.clone();
    while is_list(&next) && lookup(&next, &Value::Num(0.0)) == Value::str("`$REF`") {
        let nextpath = lookup(&next, &Value::Num(1.0));
        if seen.contains(&nextpath) {
            refval = Value::Noval;
            break;
        }
        seen.push(nextpath.clone());
        next = get_path(&spec, &nextpath, Some(&ref_def));
    }

    let mut has_sub_ref = false;
    if is_node(&refval) {
        let mut probe = |_k: &Value, v: &Value, _p: &Value, _t: &[String]| -> Value {
            if matches!(v, Value::Str(s) if s == "`$REF`") {
                has_sub_ref = true;
            }
            v.clone()
        };
        walk(refval.clone(), Some(&mut probe), None, None);
    }

    // A recursive reference stops where the data does.
    let tval = get_path_inj(
        store,
        &path_value(&slice_str_vec(&path, Some(-1), None)),
        None,
    );
    let rval = if !has_sub_ref || !tval.is_noval() {
        clone(&refval)
    } else {
        Value::Noval
    };
    let placed = !rval.is_noval();

    // The enclosing loop injects the referenced spec in this list's place, so
    // neither this pass nor this element leaves a value for modify to check.
    let grandparent = Injection::setval(inj, rval, Some(2));

    let prior = inj.borrow().prior.clone();
    if let Some(p) = prior {
        let mut b = p.borrow_mut();
        b.modify = None;
        if is_list(&grandparent) || placed {
            b.key_i -= 1;
        }
    }

    Value::skip()
}

fn srcpath_split(srcpath: &str) -> Vec<String> {
    srcpath.split('.').map(|s| s.to_string()).collect()
}

// `$EACH` — apply a child template to every entry of a list or map.
// Spec form (a list): ['`$EACH`', 'source-path', child-template]
fn transform_each(inj: &Inj, _val: &Value, _r: &str, store: &Value) -> Value {
    if !check_placement(M_VAL, "EACH", T_LIST as i64, inj) {
        return Value::Noval;
    }
    // remove remaining keys to avoid spurious processing
    inj.borrow().keys.borrow_mut().truncate(1);

    let (parent, path, nodes, base) = {
        let b = inj.borrow();
        (
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
            b.base.clone(),
        )
    };
    let args: Vec<Value> = slice(parent.clone(), Some(1), None, false)
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let ia = injector_args(&[T_STRING as i64, T_ANY as i64], &args);
    if let Value::Str(e) = &ia[0] {
        errs_push(inj, format!("$EACH: {e}"));
        return Value::Noval;
    }
    let srcpath = ia.get(1).cloned().unwrap_or(Value::Noval);
    let child = ia.get(2).cloned().unwrap_or(Value::Noval);
    let srcpath_str = srcpath.as_str().unwrap_or("").to_string();

    let srcstore = get_prop(
        store,
        &Value::str(base.clone().unwrap_or_default()),
        store.clone(),
    );
    let src = get_path_inj(&srcstore, &srcpath, Some(inj));
    let srctype = typify(&src);

    let tkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let nlen = nodes.len();
    let target = if nlen >= 2 {
        nodes[nlen - 2].clone()
    } else if nlen >= 1 {
        nodes[nlen - 1].clone()
    } else {
        Value::Noval
    };

    let tval: Vec<Value> = if srctype & (T_LIST as i64) != 0 {
        items_vec(&src).iter().map(|_| clone(&child)).collect()
    } else if srctype & (T_MAP as i64) != 0 {
        items_vec(&src)
            .iter()
            .map(|(k, _)| {
                merge(
                    &Value::list(vec![
                        clone(&child),
                        Value::map_of([(
                            S_BANNO.to_string(),
                            Value::map_of([(S_KEY.to_string(), Value::str(k.clone()))]),
                        )]),
                    ]),
                    Some(1),
                )
            })
            .collect()
    } else {
        Vec::new()
    };

    let mut rval = Value::empty_list();
    if !tval.is_empty() {
        let tcur_inner: Value = if src.is_nullish() {
            Value::Noval
        } else {
            Value::list(items_vec(&src).into_iter().map(|(_, v)| v).collect())
        };
        let ckey = path
            .get(path.len().saturating_sub(2))
            .cloned()
            .unwrap_or_default();
        let tpath = slice_str_vec(&path, Some(-1), None);
        let mut dpath: Vec<String> = vec![S_DTOP.to_string()];
        dpath.extend(srcpath_split(&srcpath_str));
        dpath.push(format!("$:{ckey}"));

        let mut tcur = Value::map_of([(ckey.clone(), tcur_inner)]);
        if tpath.len() > 1 {
            let pkey = path
                .get(path.len().saturating_sub(3))
                .cloned()
                .unwrap_or_else(|| S_DTOP.to_string());
            tcur = Value::map_of([(pkey.clone(), tcur)]);
            dpath.push(format!("$:{pkey}"));
        }

        let tval_v = Value::list(tval);
        let tinj = Injection::child(inj, 0, Rc::new(RefCell::new(vec![ckey.clone()])));
        {
            let mut b = tinj.borrow_mut();
            b.path = tpath;
            b.nodes = if nlen >= 1 {
                nodes[..nlen - 1].to_vec()
            } else {
                Vec::new()
            };
            b.parent = b.nodes.last().cloned().unwrap_or(Value::Noval);
            b.val = tval_v.clone();
            b.dpath = dpath;
            b.dparent = tcur;
        }
        let pclone = tinj.borrow().parent.clone();
        set_prop(pclone, &Value::str(ckey), tval_v.clone());
        let _ = inject_inj(tval_v.clone(), store, &tinj);
        rval = tinj.borrow().val.clone();
    }

    set_prop(target, &Value::str(tkey), rval.clone());
    get_prop(&rval, &Value::Num(0.0), Value::Noval)
}

// `$PACK` — repack a list/map into a map keyed by `$KEY`.
// Spec form (a map): { '`$PACK`': ['source-path', child-template] }
fn transform_pack(inj: &Inj, _val: &Value, _r: &str, store: &Value) -> Value {
    if !check_placement(M_KEYPRE, "PACK", T_MAP as i64, inj) {
        return Value::Noval;
    }
    let (key, parent, path, nodes, base) = {
        let b = inj.borrow();
        (
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
            b.base.clone(),
        )
    };
    let args = get_prop(&parent, &Value::str(key), Value::Noval);
    let args_vec: Vec<Value> = args
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let ia = injector_args(&[T_STRING as i64, T_ANY as i64], &args_vec);
    if let Value::Str(e) = &ia[0] {
        errs_push(inj, format!("$PACK: {e}"));
        return Value::Noval;
    }
    let srcpath = ia.get(1).cloned().unwrap_or(Value::Noval);
    let origchildspec = ia.get(2).cloned().unwrap_or(Value::Noval);
    let srcpath_str = srcpath.as_str().unwrap_or("").to_string();

    let tkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let pathsize = path.len();
    let nlen = nodes.len();
    let target = if pathsize >= 2 {
        nodes.get(pathsize - 2).cloned().unwrap_or(Value::Noval)
    } else {
        nodes
            .get(pathsize.saturating_sub(1))
            .cloned()
            .unwrap_or(Value::Noval)
    };
    let target = if target.is_noval() {
        nodes
            .get(pathsize.saturating_sub(1))
            .cloned()
            .unwrap_or(Value::Noval)
    } else {
        target
    };

    let srcstore = get_prop(
        store,
        &Value::str(base.clone().unwrap_or_default()),
        store.clone(),
    );
    let src_raw = get_path_inj(&srcstore, &srcpath, Some(inj));
    let src: Value = if is_list(&src_raw) {
        src_raw
    } else if is_map(&src_raw) {
        Value::list(
            items_vec(&src_raw)
                .into_iter()
                .map(|(k, v)| {
                    set_prop(
                        v.clone(),
                        &Value::str(S_BANNO),
                        Value::map_of([(S_KEY.to_string(), Value::str(k))]),
                    );
                    v
                })
                .collect(),
        )
    } else {
        return Value::Noval;
    };
    if src.is_nullish() {
        return Value::Noval;
    }

    let keypath = get_prop(&origchildspec, &Value::str(S_BKEY), Value::Noval);
    let childspec = del_prop(origchildspec.clone(), &Value::str(S_BKEY));
    let child = get_prop(&childspec, &Value::str(S_BVAL), childspec.clone());

    let resolve_key = |srckey: &str, srcnode: &Value| -> Value {
        if keypath.is_noval() {
            Value::str(srckey)
        } else if let Value::Str(kp) = &keypath {
            if kp.starts_with('`') {
                let m = merge(
                    &Value::list(vec![
                        Value::empty_map(),
                        store.clone(),
                        Value::map_of([(S_DTOP.to_string(), srcnode.clone())]),
                    ]),
                    Some(1),
                );
                inject(Value::str(kp.clone()), &m, None)
            } else {
                get_path_inj(srcnode, &Value::str(kp.clone()), Some(inj))
            }
        } else {
            Value::str(srckey)
        }
    };

    let tval = Value::empty_map();
    for (srckey, srcnode) in items_vec(&src) {
        let k = resolve_key(&srckey, &srcnode);
        let tchild = clone(&child);
        set_prop(tval.clone(), &k, tchild.clone());
        let anno = get_prop(&srcnode, &Value::str(S_BANNO), Value::Noval);
        if anno.is_noval() {
            del_prop(tchild, &Value::str(S_BANNO));
        } else {
            set_prop(tchild, &Value::str(S_BANNO), anno);
        }
    }

    let mut rval = Value::empty_map();
    if !is_empty(&tval) {
        let tsrc = Value::empty_map();
        for (i, (_, n)) in items_vec(&src).into_iter().enumerate() {
            let kn = if keypath.is_noval() {
                Value::Num(i as f64)
            } else {
                resolve_key("", &n)
            };
            set_prop(tsrc.clone(), &kn, n);
        }
        let tpath = slice_str_vec(&path, Some(-1), None);
        let ckey = path
            .get(path.len().saturating_sub(2))
            .cloned()
            .unwrap_or_default();
        let mut dpath: Vec<String> = vec![S_DTOP.to_string()];
        dpath.extend(srcpath_split(&srcpath_str));
        dpath.push(format!("$:{ckey}"));
        let mut tcur = Value::map_of([(ckey.clone(), tsrc)]);
        if tpath.len() > 1 {
            let pkey = path
                .get(path.len().saturating_sub(3))
                .cloned()
                .unwrap_or_else(|| S_DTOP.to_string());
            tcur = Value::map_of([(pkey.clone(), tcur)]);
            dpath.push(format!("$:{pkey}"));
        }
        let tinj = Injection::child(inj, 0, Rc::new(RefCell::new(vec![ckey.clone()])));
        {
            let mut b = tinj.borrow_mut();
            b.path = tpath;
            b.nodes = if nlen >= 1 {
                nodes[..nlen - 1].to_vec()
            } else {
                Vec::new()
            };
            b.parent = b.nodes.last().cloned().unwrap_or(Value::Noval);
            b.val = tval.clone();
            b.dpath = dpath;
            b.dparent = tcur;
        }
        let _ = inject_inj(tval.clone(), store, &tinj);
        rval = tinj.borrow().val.clone();
    }

    set_prop(target, &Value::str(tkey), rval);
    Value::Noval
}

pub fn transform(
    data: &Value,
    spec: &Value,
    injdef: Option<&InjectDef>,
) -> Result<Value, StructError> {
    let origspec = spec.clone();
    let spec_clone = clone(&origspec);

    let extra = injdef.and_then(|d| d.extra.clone());
    let collect = injdef.map(|d| d.errs.is_some()).unwrap_or(false);
    let errs = injdef
        .and_then(|d| d.errs.clone())
        .unwrap_or_else(Value::empty_list);

    // split `extra` into data-extras (non-$) and transform-extras ($)
    let mut extra_transforms = OrderedMap::new();
    let extra_data: Value = match &extra {
        None => Value::Noval,
        Some(e) => {
            let mut a = OrderedMap::new();
            for (k, v) in items_vec(e) {
                if k.starts_with(S_DS) {
                    extra_transforms.insert(k, v);
                } else {
                    a.insert(k, v);
                }
            }
            Value::map(a)
        }
    };

    // Without extra data the clone is already a private copy, so no merge.
    let data_clone = if is_empty(&extra_data) {
        clone(data)
    } else {
        merge(&Value::list(vec![clone(&extra_data), clone(data)]), None)
    };

    // build the transform store
    let origspec_for_thunk = origspec.clone();
    let mut store_base: OrderedMap<Value> = OrderedMap::new();
    store_base.insert(S_DTOP.to_string(), data_clone);
    store_base.insert(
        "$SPEC".to_string(),
        Value::func(move |_i: &Inj, _v: &Value, _r: &str, _s: &Value| origspec_for_thunk.clone()),
    );
    store_base.insert(
        "$BT".to_string(),
        Value::func(|_i: &Inj, _v: &Value, _r: &str, _s: &Value| Value::str(S_BT)),
    );
    store_base.insert(
        "$DS".to_string(),
        Value::func(|_i: &Inj, _v: &Value, _r: &str, _s: &Value| Value::str(S_DS)),
    );
    store_base.insert(
        "$WHEN".to_string(),
        Value::func(|_i: &Inj, _v: &Value, _r: &str, _s: &Value| Value::str(iso_now())),
    );
    store_base.insert("$DELETE".to_string(), Value::func(transform_delete));
    store_base.insert("$COPY".to_string(), Value::func(transform_copy));
    store_base.insert("$KEY".to_string(), Value::func(transform_key));
    store_base.insert("$ANNO".to_string(), Value::func(transform_anno));
    store_base.insert("$MERGE".to_string(), Value::func(transform_merge));
    store_base.insert("$EACH".to_string(), Value::func(transform_each));
    store_base.insert("$PACK".to_string(), Value::func(transform_pack));
    store_base.insert("$REF".to_string(), Value::func(transform_ref));
    store_base.insert("$FORMAT".to_string(), Value::func(transform_format));
    store_base.insert("$APPLY".to_string(), Value::func(transform_apply));

    let store = merge(
        &Value::list(vec![
            Value::map(store_base),
            Value::map(extra_transforms),
            Value::map_of([(S_DERRS.to_string(), errs.clone())]),
        ]),
        Some(1),
    );

    let out = inject(spec_clone, &store, injdef);

    let errlen = errs.as_list().map(|l| l.borrow().len()).unwrap_or(0);
    if errlen > 0 && !collect {
        let msgs: Vec<String> = errs
            .as_list()
            .map(|l| l.borrow().iter().map(js_string).collect())
            .unwrap_or_default();
        return Err(StructError {
            message: msgs.join(" | "),
        });
    }

    Ok(out)
}

fn iso_now() -> String {
    // best-effort ISO-8601 UTC string; the corpus can't assert the exact
    // value (it changes), so granularity to the second is fine.
    use std::time::{SystemTime, UNIX_EPOCH};
    let dur = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let secs = dur.as_secs() as i64;
    let millis = dur.subsec_millis();
    let days = secs.div_euclid(86_400);
    let tod = secs.rem_euclid(86_400);
    let (h, m, s) = (tod / 3600, (tod % 3600) / 60, tod % 60);
    let (y, mo, d) = civil_from_days(days);
    format!("{y:04}-{mo:02}-{d:02}T{h:02}:{m:02}:{s:02}.{millis:03}Z")
}

fn civil_from_days(z: i64) -> (i64, i64, i64) {
    // Howard Hinnant's algorithm.
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}

// ---- validate --------------------------------------------------------

fn path_value(path: &[String]) -> Value {
    Value::list(path.iter().cloned().map(Value::Str).collect())
}

fn invalid_type_msg(path: &[String], needtype: &str, vt: i64, v: &Value) -> String {
    let vs = if v.is_nullish() {
        "no value".to_string()
    } else {
        stringify(v, None, false)
    };
    let field_part = if path.len() > 1 {
        format!("field {} to be ", pathify(&path_value(path), Some(1), None))
    } else {
        String::new()
    };
    let type_part = if !v.is_nullish() {
        format!("{}{}", type_name(vt), S_VIZ)
    } else {
        String::new()
    };
    format!("Expected {field_part}{needtype}, but found {type_part}{vs}.")
}

fn validate_string(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (dparent, key, path) = {
        let b = inj.borrow();
        (b.dparent.clone(), b.key.clone(), b.path.clone())
    };
    let out = lookup(&dparent, &Value::str(key));
    let t = typify(&out);
    if t & (T_STRING as i64) == 0 {
        errs_push(inj, invalid_type_msg(&path, "string", t, &out));
        return out;
    }
    if matches!(&out, Value::Str(s) if s.is_empty()) {
        errs_push(
            inj,
            format!(
                "Empty string at {}",
                pathify(&path_value(&path), Some(1), None)
            ),
        );
    }
    out
}

fn validate_type(inj: &Inj, _v: &Value, r: &str, _store: &Value) -> Value {
    let tname: String = r.chars().skip(1).collect::<String>().to_lowercase();

    // $NIL is absent or null.
    let typev: i64 = match TYPENAME.iter().position(|x| *x == tname) {
        Some(idx) => 1i64 << (31 - idx as i64),
        None => 0,
    } | if S_nil == tname { T_NULL as i64 } else { 0 };
    let (dparent, key, path) = {
        let b = inj.borrow();
        (b.dparent.clone(), b.key.clone(), b.path.clone())
    };
    let out = lookup(&dparent, &Value::str(key));
    let t = typify(&out);
    if t & typev == 0 {
        errs_push(inj, invalid_type_msg(&path, &tname, t, &out));
    }
    out
}

fn validate_any(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (dparent, key) = {
        let b = inj.borrow();
        (b.dparent.clone(), b.key.clone())
    };
    lookup(&dparent, &Value::str(key))
}

/// Render a list of tvals as `"a, b, c"`, lowering `` `$NAME` `` -> `name`.
fn tvals_desc(tvals: &[Value]) -> String {
    tvals.iter().map(specdesc).collect::<Vec<_>>().join(", ")
}

// Map / list `$CHILD`: apply a child template to every direct child.
fn validate_child(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, key, parent, path, dparent) = {
        let b = inj.borrow();
        (
            b.mode,
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.dparent.clone(),
        )
    };

    if mode == M_KEYPRE {
        let childtm = get_prop(&parent, &Value::str(key), Value::Noval);
        let pkey = path
            .get(path.len().saturating_sub(2))
            .cloned()
            .unwrap_or_default();
        let mut tval = get_prop(&dparent, &Value::str(pkey), Value::Noval);
        if tval.is_noval() {
            tval = Value::empty_map();
        } else if !is_map(&tval) {
            // validation_modify reports the mismatch, once.
            return Value::Noval;
        }
        let ckeys = ownkeys(inj, &tval);
        for ck in ckeys {
            set_prop(parent.clone(), &Value::str(ck.clone()), clone(&childtm));
            inj.borrow().keys.borrow_mut().push(ck);
        }
        Injection::setval(inj, Value::Noval, None);
        return Value::Noval;
    }

    if mode == M_VAL {
        if !is_list(&parent) {
            errs_push(inj, "Invalid $CHILD as value".to_string());
            return Value::Noval;
        }
        // List $CHILD template (canonical `_lookup(parent, 1)`): preserve a
        // null template literally rather than dropping it as Group A would.
        let childtm = lookup(&parent, &Value::Num(1.0));
        if dparent.is_noval() {
            slice(parent.clone(), Some(0), Some(0), true); // empty default
            return Value::Noval;
        }
        if !is_list(&dparent) {
            let plen = parent.as_list().map(|l| l.borrow().len()).unwrap_or(0) as i64;
            inj.borrow_mut().key_i = plen;
            return dparent;
        }
        let dlen = dparent.as_list().map(|l| l.borrow().len()).unwrap_or(0);
        for n in 0..dlen {
            set_prop(parent.clone(), &Value::Num(n as f64), clone(&childtm));
        }
        slice(parent.clone(), Some(0), Some(dlen as i64), true);

        // NOTE: modifying inj! This extends the child value loop in inject
        // to cover every cloned child.
        {
            let keys = inj.borrow().keys.clone();
            let plen = parent.as_list().map(|l| l.borrow().len()).unwrap_or(0);
            let mut ks = keys.borrow_mut();
            for ckey_i in ks.len()..plen {
                ks.push(str_key(Value::Num(ckey_i as f64)));
            }
        }

        // Restart the child value loop at the first element (the loop
        // increments key_i on resume) so that the first element is also
        // validated against the child template.
        inj.borrow_mut().key_i = -1;

        // SKIP leaves the cloned child template in place at the first
        // element so the resumed loop can validate it.
        return Value::skip();
    }

    Value::Noval
}

// The members a spec does not name: the map form is a key, the list form a
// tuple's last item. Each places clones of its spec for the loop to check.
fn validate_rest(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, key, parent, path, dparent, key_i, keys, prior) = {
        let b = inj.borrow();
        (
            b.mode,
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.dparent.clone(),
            b.key_i,
            b.keys.clone(),
            b.prior.clone(),
        )
    };

    if mode == M_KEYPRE {
        let resttm = lookup(&parent, &Value::str(key));
        let pkey = path
            .get(path.len().saturating_sub(2))
            .cloned()
            .unwrap_or_default();
        let tval = get_prop(&dparent, &Value::str(pkey), Value::Noval);
        if is_map(&tval) {
            for ckey in ownkeys(inj, &tval) {
                if !keys.borrow().contains(&ckey) {
                    set_prop(parent.clone(), &Value::str(ckey.clone()), clone(&resttm));
                    keys.borrow_mut().push(ckey);
                }
            }
        }
        Injection::setval(inj, Value::Noval, None);
        return Value::Noval;
    }

    let prior = match prior {
        Some(p) if M_VAL == mode && 0 == key_i && is_list(&p.borrow().parent) => p,
        _ => {
            let fpath = path.get(1..).unwrap_or_default();
            errs_push(
                inj,
                restmsg(fpath, " must be the last element of an array."),
            );
            return Value::Noval;
        }
    };

    inj.borrow_mut().key_i = keys.borrow().len() as i64;

    let (tuple, slot, dlist, pkeys) = {
        let mut p = prior.borrow_mut();
        p.modify = None;
        let slot = list_key(&Value::str(p.key.clone())).unwrap_or(0);
        (p.parent.clone(), slot, p.dparent.clone(), p.keys.clone())
    };
    let numitems = if is_list(&dlist) { size(&dlist) } else { 0 };

    if numitems <= slot {
        Injection::setval(inj, Value::Noval, Some(2));
        return Value::skip();
    }

    let resttm = lookup(&parent, &Value::Num(1.0));
    for i in slot..numitems {
        set_prop(tuple.clone(), &Value::Num(i as f64), clone(&resttm));
    }
    {
        let mut ks = pkeys.borrow_mut();
        for i in ks.len() as i64..numitems {
            ks.push(str_key(Value::Num(i as f64)));
        }
    }

    prior.borrow_mut().key_i -= 1;
    Value::skip()
}

fn restmsg(path: &[String], problem: &str) -> String {
    format!(
        "The $REST validator at field {}{problem}",
        pathify(&path_value(path), None, None)
    )
}

// `$EXACT`: value must equal a literal exactly (no shape coercion).
fn validate_exact(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, parent, key, key_i) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.key.clone(), b.key_i)
    };
    if mode != M_VAL {
        del_prop(parent, &Value::str(key));
        return Value::Noval;
    }
    if !is_list(&parent) || key_i != 0 {
        let path = inj.borrow().path.clone();
        errs_push(
            inj,
            format!(
                "The $EXACT validator at field {} must be the first element of an array.",
                pathify(&path_value(&path), Some(1), Some(1))
            ),
        );
        return Value::Noval;
    }
    let cval = slotval(inj);
    let keylen = inj.borrow().keys.borrow().len() as i64;
    inj.borrow_mut().key_i = keylen;

    // Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
    Injection::setval(inj, cval.clone(), Some(2));
    {
        let mut b = inj.borrow_mut();
        let n = b.path.len();
        b.path.truncate(n.saturating_sub(1));
    }
    let path_after = inj.borrow().path.clone();
    let tvals: Vec<Value> = slice(parent.clone(), Some(1), None, false)
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    if tvals.is_empty() {
        errs_push(
            inj,
            format!(
                "The $EXACT validator at field {} must have at least one argument.",
                pathify(&path_value(&path_after), Some(1), Some(1))
            ),
        );
        return Value::skip();
    }
    for tval in &tvals {
        if deepequal(tval, &cval) {
            return Value::skip();
        }
    }
    let valdesc = tvals_desc(&tvals);
    let need = format!(
        "{}exactly equal to {}{}",
        if path_after.len() > 1 { "" } else { "value " },
        if tvals.len() == 1 { "" } else { "one of " },
        valdesc
    );
    errs_push(
        inj,
        invalid_type_msg(&path_after, &need, typify(&cval), &cval),
    );
    Value::skip()
}

// Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
// count is an integer, or a map holding min, max or both.
fn validate_nof(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validatecount(inj, store, "$NOF", true)
}

// Every spec admits the value: ['`$ALL`', spec, ...].
fn validate_all(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validatecount(inj, store, "$ALL", false)
}

// The counting list directives. Without a count, every spec has to admit.
fn validatecount(inj: &Inj, store: &Value, name: &str, counted: bool) -> Value {
    let (mode, parent, key_i) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.key_i)
    };
    if mode != M_VAL {
        return Value::Noval;
    }
    if !is_list(&parent) || key_i != 0 {
        let path = inj.borrow().path.clone();
        errs_push(
            inj,
            format!(
                "The {name} validator at field {} must be the first element of an array.",
                pathify(&path_value(&path), Some(1), Some(1))
            ),
        );
        return Value::Noval;
    }

    let cval = slotval(inj);

    let keylen = inj.borrow().keys.borrow().len() as i64;
    inj.borrow_mut().key_i = keylen;

    // Replace the directive's list with the data value. Each return is SKIP, so
    // that inject leaves the detached list alone and validates nothing in it.
    Injection::setval(inj, cval.clone(), Some(2));

    {
        let mut b = inj.borrow_mut();
        let n = b.path.len();
        b.path.truncate(n.saturating_sub(1));
    }
    let path = inj.borrow().path.clone();

    let count = if counted {
        lookup(&parent, &Value::Num(1.0))
    } else {
        Value::Noval
    };
    let argsfrom = if counted { 2 } else { 1 };
    let tvals: Vec<Value> = slice(parent.clone(), Some(argsfrom), None, false)
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let numtvals = tvals.len() as i64;
    let field = format!(
        "The {name} validator at field {}",
        pathify(&path_value(&path), Some(1), None)
    );

    if 0 == numtvals {
        errs_push(
            inj,
            format!(
                "{field}{} at least one argument.",
                if counted {
                    " must have a count and"
                } else {
                    " must have"
                }
            ),
        );
        return Value::skip();
    }

    let (lo, hi, countdesc) = if counted {
        nofcount(&count, numtvals)
    } else {
        (numtvals, numtvals, Some("all".to_string()))
    };

    let Some(countdesc) = countdesc else {
        errs_push(
            inj,
            format!(
                "{field} has an invalid count: {}.",
                stringify(&count, None, false)
            ),
        );
        return Value::skip();
    };

    let mut admitted: i64 = 0;
    for (t_i, tval) in tvals.iter().enumerate() {
        let left = numtvals - t_i as i64;

        // Stop once the specs left cannot change the verdict.
        if hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi) {
            break;
        }

        if admits(&cval, tval, inj, store, None) {
            admitted += 1;
        }
    }

    if admitted < lo || hi < admitted {
        errs_push(
            inj,
            invalid_type_msg(
                &path,
                &format!("{countdesc} of {}", tvals_desc(&tvals)),
                typify(&cval),
                &cval,
            ),
        );
    }

    Value::skip()
}

// The value's length is within a bound: ['`$LEN`', bound, spec?], where the
// bound is as for a $NOF count. A string's length is in code points.
fn validate_len(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validatebound(inj, store, "$LEN")
}

// The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
// bound holds min or gt, max or lt, or one of each.
fn validate_range(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validatebound(inj, store, "$RANGE")
}

fn validate_like(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validatebound(inj, store, "$LIKE")
}

// The bounding list directives: a bound or pattern, then at most one spec that also admits.
fn validatebound(inj: &Inj, store: &Value, name: &str) -> Value {
    let (mode, parent, key_i) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.key_i)
    };
    if mode != M_VAL {
        return Value::Noval;
    }
    if !is_list(&parent) || key_i != 0 {
        let path = inj.borrow().path.clone();
        errs_push(
            inj,
            format!(
                "The {name} validator at field {} must be the first element of an array.",
                pathify(&path_value(&path), Some(1), Some(1))
            ),
        );
        return Value::Noval;
    }

    let cval = slotval(inj);

    let keylen = inj.borrow().keys.borrow().len() as i64;
    inj.borrow_mut().key_i = keylen;

    // As for the counting directives: SKIP keeps inject off the detached list.
    Injection::setval(inj, cval.clone(), Some(2));

    {
        let mut b = inj.borrow_mut();
        let n = b.path.len();
        b.path.truncate(n.saturating_sub(1));
    }
    let path = inj.borrow().path.clone();

    let field = format!(
        "The {name} validator at field {}",
        pathify(&path_value(&path), Some(1), None)
    );
    let nargs = size(&parent) - 1;
    let islen = "$LEN" == name;
    let islike = "$LIKE" == name;
    let argname = if islike { "pattern" } else { "bound" };

    if !(1..=2).contains(&nargs) {
        errs_push(
            inj,
            format!("{field} must have a {argname} and at most one spec."),
        );
        return Value::skip();
    }

    let bound = lookup(&parent, &Value::Num(1.0));
    let like = if islike { likere(&bound) } else { None };
    let (lo, hi, desc) = if islen {
        lenbound(&bound)
    } else if islike {
        (0, 0, like.map(|pattern| format!("like /{pattern}/")))
    } else {
        (0, 0, rangedesc(&bound))
    };

    let Some(desc) = desc else {
        errs_push(
            inj,
            format!(
                "{field} has an invalid {argname}: {}.",
                stringify(&bound, None, false)
            ),
        );
        return Value::skip();
    };

    let ctype = typify(&cval);

    if 2 == nargs {
        let spec = lookup(&parent, &Value::Num(2.0));
        if !admits(&cval, &spec, inj, store, None) {
            errs_push(
                inj,
                invalid_type_msg(&path, &tvals_desc(&[spec]), ctype, &cval),
            );
            return Value::skip();
        }
    }

    let (needtype, needbits) = if islen {
        ("string, list or map", (T_STRING | T_LIST | T_MAP) as i64)
    } else if islike {
        ("string", T_STRING as i64)
    } else {
        ("number", T_NUMBER as i64)
    };

    if 0 == needbits & ctype {
        errs_push(inj, invalid_type_msg(&path, needtype, ctype, &cval));
        return Value::skip();
    }

    let inbound = if islen {
        let len = match &cval {
            Value::Str(s) => s.chars().count() as i64,
            Value::Map(_) => ownkeys(inj, &cval).len() as i64,
            _ => size(&cval),
        };
        lo <= len && (-1 == hi || len <= hi)
    } else if islike {
        re_test(like.unwrap_or_default(), cval.as_str().unwrap_or_default())
    } else {
        inrange(&bound, &cval)
    };

    if !inbound {
        let need = format!("{}{desc}", if path.len() > 1 { "" } else { "value " });
        errs_push(inj, invalid_type_msg(&path, &need, ctype, &cval));
    }

    Value::skip()
}

// The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
// which are absent when the bound is invalid.
fn lenbound(bound: &Value) -> (i64, i64, Option<String>) {
    let (lo, hi, countdesc) = nofcount(bound, -1);

    if countdesc.is_none() {
        return (0, 0, None);
    }

    let desc = if lo == hi {
        lo.to_string()
    } else if -1 == hi {
        format!("at least {lo}")
    } else if 0 == lo {
        format!("at most {hi}")
    } else {
        format!("{lo} to {hi}")
    };

    (lo, hi, Some(format!("of length {desc}")))
}

// A $LIKE pattern, absent unless the port's own regex engine compiles it.
fn likere(pattern: &Value) -> Option<&str> {
    let pattern = pattern.as_str()?;
    re_compile(pattern).ok().map(|_| pattern)
}

// The words for a $RANGE bound, which are absent when the bound is invalid.
fn rangedesc(bound: &Value) -> Option<String> {
    if !is_map(bound) {
        return None;
    }

    let [min, max, gt, lt] = ["min", "max", "gt", "lt"].map(|k| lookup(bound, &Value::str(k)));
    let lower = if min.is_noval() { &gt } else { &min };
    let upper = if max.is_noval() { &lt } else { &max };
    let given = [&min, &max, &gt, &lt];

    let valid = 0 < size(bound)
        && size(bound) == given.iter().filter(|n| !n.is_noval()).count() as i64
        && (min.is_noval() || gt.is_noval())
        && (max.is_noval() || lt.is_noval())
        && given
            .iter()
            .all(|n| n.is_noval() || 0 != (T_NUMBER as i64 & typify(n)))
        && match (lower.as_num(), upper.as_num()) {
            (Some(l), Some(u)) => l <= u,
            _ => true,
        };

    if !valid {
        return None;
    }

    let words = |word: &str, n: &Value| format!("{word} {}", stringify(n, None, false));
    let lowerdesc = if !min.is_noval() {
        Some(words("at least", &min))
    } else if !gt.is_noval() {
        Some(words("greater than", &gt))
    } else {
        None
    };
    let upperdesc = if !max.is_noval() {
        Some(words("at most", &max))
    } else if !lt.is_noval() {
        Some(words("less than", &lt))
    } else {
        None
    };

    Some(
        [lowerdesc, upperdesc]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join(" and "),
    )
}

// A number within a valid $RANGE bound.
fn inrange(bound: &Value, val: &Value) -> bool {
    let Some(v) = val.as_num() else {
        return false;
    };
    let limit = |key: &str| lookup(bound, &Value::str(key)).as_num();

    limit("min").into_iter().all(|b| b <= v)
        && limit("max").into_iter().all(|b| v <= b)
        && limit("gt").into_iter().all(|b| b < v)
        && limit("lt").into_iter().all(|b| v < b)
}

// Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
fn validate_keys(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    let (mode, key, parent, path, dparent) = {
        let b = inj.borrow();
        (
            b.mode,
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.dparent.clone(),
        )
    };

    if M_KEYPRE != mode {
        errs_push(inj, keyonlymsg("$KEYS", &path));
        return Value::Noval;
    }

    let keyspec = lookup(&parent, &Value::str(key));
    let pkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let tval = get_prop(&dparent, &Value::str(pkey), Value::Noval);

    if is_map(&tval) {
        for ckey in ownkeys(inj, &tval) {
            if !admits(&Value::str(ckey.clone()), &keyspec, inj, store, None) {
                errs_push(
                    inj,
                    format!(
                        "Expected key {ckey} at field {} to match {}.",
                        pathify(&path_value(&path), Some(1), Some(1)),
                        specdesc(&keyspec)
                    ),
                );
            }
        }
    }

    Injection::setval(inj, Value::Noval, None);
    Value::Noval
}

// The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
// Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
fn validate_match(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, key, parent, keys, path, dparent, prior) = {
        let b = inj.borrow();
        (
            b.mode,
            b.key.clone(),
            b.parent.clone(),
            b.keys.clone(),
            b.path.clone(),
            b.dparent.clone(),
            b.prior.clone(),
        )
    };

    if M_KEYPRE != mode {
        errs_push(inj, keyonlymsg("$MATCH", &path));
        return Value::Noval;
    }

    let matchtm = lookup(&parent, &Value::str(key));
    let pkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let tval = get_prop(&dparent, &Value::str(pkey), Value::Noval);
    let field = format!(
        "The $MATCH validator at field {}",
        pathify(&path_value(&path), Some(1), Some(1))
    );

    Injection::setval(inj, Value::Noval, None);

    // Patterns name keys, so the map is closed even when they find none.
    if let Some(p) = prior {
        p.borrow_mut().named = true;
    }

    if !is_map(&matchtm) {
        errs_push(inj, format!("{field} must be a map of patterns."));
        return Value::Noval;
    }

    let pats = keysof_vec(&matchtm);
    let mut likes: Vec<String> = Vec::new();
    for pat in &pats {
        let patval = Value::str(pat.clone());
        let Some(like) = likere(&patval) else {
            errs_push(inj, format!("{field} has an invalid pattern: {pat}."));
            return Value::Noval;
        };
        likes.push(like.to_string());
    }

    if is_map(&tval) {
        for ckey in ownkeys(inj, &tval) {
            if keys.borrow().contains(&ckey) {
                continue;
            }

            let mut found: Vec<Value> = Vec::new();
            for (p_i, pat) in pats.iter().enumerate() {
                if re_test(&likes[p_i], &ckey) {
                    found.push(clone(&lookup(&matchtm, &Value::str(pat.clone()))));
                }
            }

            if !found.is_empty() {
                let placed = if 1 == found.len() {
                    found.remove(0)
                } else {
                    flatten(
                        &Value::list(vec![
                            Value::list(vec![Value::str("`$ALL`")]),
                            Value::list(found),
                        ]),
                        None,
                    )
                };
                set_prop(parent.clone(), &Value::str(ckey.clone()), placed);
                keys.borrow_mut().push(ckey);
            }
        }
    }

    Value::Noval
}

// Definitions a $REF can name, which the data is never matched against:
// { '`$DEFS`': { name: spec, ... } }.
fn validate_defs(inj: &Inj, _v: &Value, _r: &str, _store: &Value) -> Value {
    let (mode, path) = {
        let b = inj.borrow();
        (b.mode, b.path.clone())
    };

    if M_KEYPRE != mode {
        errs_push(inj, keyonlymsg("$DEFS", &path));
        return Value::Noval;
    }

    Injection::setval(inj, Value::Noval, None);
    Value::Noval
}

fn keyonlymsg(name: &str, path: &[String]) -> String {
    format!(
        "The {name} validator at field {} must be a key of a map.",
        pathify(&path_value(path), Some(1), None)
    )
}

// A spec as an error message shows it.
fn specdesc(spec: &Value) -> String {
    R_TRANSFORM_NAME
        .replace_all(
            &stringify(spec, None, false),
            |caps: &crate::re::Captures<'_>| caps[1].to_lowercase(),
        )
        .to_string()
}

// The number of a list's items that a spec admits is within a count:
// ['`$CONTAINS`', count, spec], where the count is as for $NOF.
fn validate_contains(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validateitems(inj, store, "$CONTAINS")
}

// No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
// its map items hold equal values there: ['`$UNIQUE`', key].
fn validate_unique(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    validateitems(inj, store, "$UNIQUE")
}

// The list directives that read a list's items.
fn validateitems(inj: &Inj, store: &Value, name: &str) -> Value {
    let (mode, parent, key_i) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.key_i)
    };
    if M_VAL != mode {
        return Value::Noval;
    }
    if !is_list(&parent) || 0 != key_i {
        let path = inj.borrow().path.clone();
        errs_push(
            inj,
            format!(
                "The {name} validator at field {} must be the first element of an array.",
                pathify(&path_value(&path), Some(1), Some(1))
            ),
        );
        return Value::Noval;
    }

    let cval = slotval(inj);

    let keylen = inj.borrow().keys.borrow().len() as i64;
    inj.borrow_mut().key_i = keylen;

    // As for the counting directives: SKIP keeps inject off the detached list.
    Injection::setval(inj, cval.clone(), Some(2));

    {
        let mut b = inj.borrow_mut();
        let n = b.path.len();
        b.path.truncate(n.saturating_sub(1));
    }
    let path = inj.borrow().path.clone();

    let field = format!(
        "The {name} validator at field {}",
        pathify(&path_value(&path), Some(1), None)
    );
    let nargs = size(&parent) - 1;
    let contains = "$CONTAINS" == name;

    if if contains { 2 != nargs } else { 1 < nargs } {
        errs_push(
            inj,
            format!(
                "{field}{}",
                if contains {
                    " must have a count and one spec."
                } else {
                    " must have at most one key."
                }
            ),
        );
        return Value::skip();
    }

    let arg = lookup(&parent, &Value::Num(1.0));
    let numitems = if is_list(&cval) { size(&cval) } else { 0 };
    let (lo, hi, countdesc) = if contains {
        nofcount(&arg, numitems)
    } else {
        (0, 0, Some(String::new()))
    };
    let validarg = if contains {
        countdesc.is_some()
    } else {
        0 == nargs || matches!(&arg, Value::Str(s) if !s.is_empty())
    };

    if !validarg {
        errs_push(
            inj,
            format!(
                "{field} has an invalid {}: {}.",
                if contains { "count" } else { "key" },
                stringify(&arg, None, false)
            ),
        );
        return Value::skip();
    }

    if !is_list(&cval) {
        errs_push(inj, invalid_type_msg(&path, "list", typify(&cval), &cval));
        return Value::skip();
    }

    let item = |i: i64| lookup(&cval, &Value::Num(i as f64));

    if contains {
        let tval = lookup(&parent, &Value::Num(2.0));

        let mut admitted: i64 = 0;
        for i_i in 0..numitems {
            let left = numitems - i_i;

            // Stop once the items left cannot change the verdict.
            if hi < admitted || admitted + left < lo || (lo <= admitted && admitted + left <= hi) {
                break;
            }

            if admits(&item(i_i), &tval, inj, store, None) {
                admitted += 1;
            }
        }

        if admitted < lo || hi < admitted {
            let needtype = format!(
                "a list containing {} of {}",
                countdesc.unwrap_or_default(),
                specdesc(&tval)
            );
            errs_push(
                inj,
                invalid_type_msg(&path, &needtype, typify(&cval), &cval),
            );
        }

        return Value::skip();
    }

    // The values to compare, and the item each came from. With a key, an item
    // that lacks it is not compared.
    let ukey = if 0 == nargs { None } else { arg.as_str() };
    let mut uvals: Vec<Value> = Vec::new();
    let mut uitems: Vec<i64> = Vec::new();
    for i_i in 0..numitems {
        let it = item(i_i);
        match ukey {
            None => {
                uvals.push(it);
                uitems.push(i_i);
            }
            Some(_) if !is_map(&it) => {
                let mut ipath = path.clone();
                ipath.push(str_key(Value::Num(i_i as f64)));
                errs_push(inj, invalid_type_msg(&ipath, "map", typify(&it), &it));
            }
            Some(k) => {
                let uval = lookup(&it, &Value::str(k));
                if !uval.is_noval() {
                    uvals.push(uval);
                    uitems.push(i_i);
                }
            }
        }
    }

    for b_i in 1..uvals.len() {
        for a_i in 0..b_i {
            if deepequal(&uvals[a_i], &uvals[b_i]) {
                errs_push(
                    inj,
                    format!(
                        "Expected unique {} at field {}, but {} and {} are both: {}.",
                        ukey.unwrap_or("items"),
                        pathify(&path_value(&path), Some(1), None),
                        uitems[a_i],
                        uitems[b_i],
                        stringify(&uvals[b_i], None, false)
                    ),
                );
                return Value::skip();
            }
        }
    }

    Value::skip()
}

// The spec a condition picks: ['`$IF`', cond, then, else?], then when the
// condition admits the value. The condition is read as a select query is.
fn validate_if(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    let (mode, parent, key_i, prior) = {
        let b = inj.borrow();
        (b.mode, b.parent.clone(), b.key_i, b.prior.clone())
    };
    if M_VAL != mode {
        return Value::Noval;
    }

    let prior = match prior {
        Some(p) if is_list(&parent) && 0 == key_i => p,
        _ => {
            let path = inj.borrow().path.clone();
            errs_push(
                inj,
                format!(
                    "The $IF validator at field {} must be the first element of an array.",
                    pathify(&path_value(&path), Some(1), Some(1))
                ),
            );
            return Value::Noval;
        }
    };

    let cval = slotval(inj);
    let nargs = size(&parent) - 1;

    let keylen = inj.borrow().keys.borrow().len() as i64;
    inj.borrow_mut().key_i = keylen;

    if !(2..=3).contains(&nargs) {
        Injection::setval(inj, cval, Some(2));
        let path = inj.borrow().path.clone();
        errs_push(
            inj,
            format!(
                "The $IF validator at field {} must have a condition, a spec, and at most one other spec.",
                pathify(&path_value(&path), Some(1), Some(1))
            ),
        );
        return Value::skip();
    }

    let admitted = admitsquery(&cval, &lookup(&parent, &Value::Num(1.0)), inj, store);

    // Without an else, a value the condition refuses stands as it is.
    if !admitted && 2 == nargs {
        Injection::setval(inj, cval, Some(2));
        return Value::skip();
    }

    let branch = clone(&lookup(
        &parent,
        &Value::Num(if admitted { 2.0 } else { 3.0 }),
    ));

    // The branch takes this list's place and is validated there. Neither this
    // pass nor this element leaves a value for modify to check.
    prior.borrow_mut().modify = None;

    let isroot = prior.borrow().prior.is_none();
    if isroot {
        // A root has no enclosing loop to inject the branch, so validate it here.
        let vstore = merge(
            &Value::list(vec![Value::empty_map(), store.clone()]),
            Some(1),
        );
        set_prop(vstore.clone(), &Value::str(S_DTOP), cval.clone());
        let (errs, meta) = {
            let b = inj.borrow();
            (b.errs.clone(), b.meta.clone())
        };
        let vd = InjectDef {
            extra: Some(vstore),
            errs: Some(errs),
            meta: Some(meta),
            ..Default::default()
        };
        let out = validate(&cval, &branch, Some(&vd)).unwrap_or(Value::Noval);
        Injection::setval(inj, out, Some(2));
    } else {
        Injection::setval(inj, branch, Some(2));
        prior.borrow_mut().key_i -= 1;
    }

    Value::skip()
}

/// `_validation` — the modify hook installed by `validate` (runs after the
/// per-key special commands).
fn validation_modify(pval: &Value, key: &Value, parent: &Value, inj: &Inj, _store: &Value) {
    if pval.is_skip() {
        return;
    }
    let (meta, dparent, path, named) = {
        let b = inj.borrow();
        (b.meta.clone(), b.dparent.clone(), b.path.clone(), b.named)
    };
    let exact = matches!(
        get_prop(&meta, &Value::str(S_BEXACT), Value::Bool(false)),
        Value::Bool(true)
    );
    let cval = get_prop(&dparent, key, Value::Noval);
    if !exact && cval.is_noval() {
        return;
    }
    let ptype = typify(pval);
    // Skip only a whole command: any other text that holds a $ is compared.
    if matches!(pval, Value::Str(s) if R_COMMAND_FULL.is_match(s)) {
        return;
    }
    let ctype = typify(&cval);
    if ptype != ctype && !pval.is_noval() {
        errs_push(
            inj,
            invalid_type_msg(&path, &type_name(ptype), ctype, &cval),
        );
        return;
    }

    if is_map(&cval) {
        if !is_map(pval) {
            errs_push(
                inj,
                invalid_type_msg(&path, &type_name(ptype), ctype, &cval),
            );
            return;
        }
        let ckeys = ownkeys(inj, &cval);
        let pkeys = keysof_vec(pval);
        let open = matches!(
            get_prop(pval, &Value::str(S_BOPEN), Value::Noval),
            Value::Bool(true)
        );
        // Only a spec written as {} is open, even if named keys resolved away.
        if (!pkeys.is_empty() || named) && !open {
            // Literal presence: the shape must be checked with a raw lookup
            // (canonical TS `NONE === _lookup(pval, ckey)`); the Group A
            // has_key would treat a null-valued shape slot as absent.
            let badkeys: Vec<String> = ckeys
                .iter()
                .filter(|ck| lookup(pval, &Value::str((*ck).clone())).is_noval())
                .cloned()
                .collect();
            if !badkeys.is_empty() {
                errs_push(
                    inj,
                    format!(
                        "Unexpected keys at field {}{}{}",
                        pathify(&path_value(&path), Some(1), None),
                        S_VIZ,
                        badkeys.join(", ")
                    ),
                );
            }
        } else {
            merge(&Value::list(vec![pval.clone(), cval.clone()]), None);
            if is_node(pval) {
                del_prop(pval.clone(), &Value::str(S_BOPEN));
            }
        }
    } else if is_list(&cval) {
        if !is_list(pval) {
            errs_push(
                inj,
                invalid_type_msg(&path, &type_name(ptype), ctype, &cval),
            );
        } else if 0 < size(pval) {
            // Closed list, so reject items past the end of the shape.
            let badkeys: Vec<String> = (size(pval)..size(&cval))
                .map(|i| str_key(Value::Num(i as f64)))
                .collect();
            if !badkeys.is_empty() {
                errs_push(
                    inj,
                    format!(
                        "Unexpected keys at field {}{}{}",
                        pathify(&path_value(&path), Some(1), None),
                        S_VIZ,
                        badkeys.join(", ")
                    ),
                );
            }
        } else {
            // Empty spec list [] means list can be open (any items).
            merge(&Value::list(vec![pval.clone(), cval.clone()]), None);
        }
    } else if exact {
        if &cval != pval {
            let pathmsg = if path.len() > 1 {
                format!(
                    "at field {}{}",
                    pathify(&path_value(&path), Some(1), None),
                    S_VIZ
                )
            } else {
                String::new()
            };
            errs_push(
                inj,
                format!(
                    "Value {}{} should equal {}{}",
                    pathmsg,
                    js_string(&cval),
                    js_string(pval),
                    S_DT
                ),
            );
        }
    } else {
        set_prop(parent.clone(), key, cval.clone());
    }
}

/// `_validatehandler` — `getpath`/`_injectstr` handler installed by `validate`.
fn validatehandler(inj: &Inj, val: &Value, r: &str, store: &Value) -> Value {
    // Only a value's reference in backticks leads to metadata: a plain text is its own ref.
    let isref = {
        let b = inj.borrow();
        b.mode == M_VAL && !matches!(&b.val, Value::Str(s) if s == r)
    };
    let caps = if isref { R_META_PATH.captures(r) } else { None };
    if let Some(caps) = caps {
        if &caps[2] == "=" {
            Injection::setval(
                inj,
                Value::list(vec![Value::str(S_BEXACT), val.clone()]),
                None,
            );
        } else {
            Injection::setval(inj, val.clone(), None);
        }
        inj.borrow_mut().key_i = -1;
        return Value::skip();
    }
    inject_handler(inj, val, r, store)
}

pub fn validate(
    data: &Value,
    spec: &Value,
    injdef: Option<&InjectDef>,
) -> Result<Value, StructError> {
    let extra = injdef.and_then(|d| d.extra.clone());
    let collect = injdef.map(|d| d.errs.is_some()).unwrap_or(false);
    let errs = injdef
        .and_then(|d| d.errs.clone())
        .unwrap_or_else(Value::empty_list);

    // build the validator store
    let mut vmap: OrderedMap<Value> = OrderedMap::new();
    for k in [
        "$DELETE", "$COPY", "$KEY", "$META", "$MERGE", "$EACH", "$PACK",
    ] {
        vmap.insert(k.to_string(), Value::Null);
    }
    vmap.insert("$STRING".to_string(), CHECK_STRING.with(Value::clone));
    for k in [
        "$NUMBER",
        "$INTEGER",
        "$DECIMAL",
        "$BOOLEAN",
        "$NULL",
        "$NIL",
        "$MAP",
        "$LIST",
        "$FUNCTION",
        "$INSTANCE",
    ] {
        vmap.insert(k.to_string(), CHECK_TYPE.with(Value::clone));
    }
    vmap.insert("$ANY".to_string(), Value::func(validate_any));
    vmap.insert("$CHILD".to_string(), Value::func(validate_child));
    vmap.insert("$EXACT".to_string(), Value::func(validate_exact));
    vmap.insert("$NOF".to_string(), Value::func(validate_nof));
    vmap.insert("$ALL".to_string(), Value::func(validate_all));
    vmap.insert("$LEN".to_string(), Value::func(validate_len));
    vmap.insert("$RANGE".to_string(), Value::func(validate_range));
    vmap.insert("$LIKE".to_string(), Value::func(validate_like));
    vmap.insert("$REST".to_string(), Value::func(validate_rest));
    vmap.insert("$KEYS".to_string(), Value::func(validate_keys));
    vmap.insert("$MATCH".to_string(), Value::func(validate_match));
    vmap.insert("$CONTAINS".to_string(), Value::func(validate_contains));
    vmap.insert("$UNIQUE".to_string(), Value::func(validate_unique));
    vmap.insert("$IF".to_string(), Value::func(validate_if));
    vmap.insert("$DEFS".to_string(), Value::func(validate_defs));

    let extra_or_empty = match &extra {
        Some(e) => e.clone(),
        None => Value::empty_map(),
    };
    let store = merge(
        &Value::list(vec![
            Value::map(vmap),
            extra_or_empty,
            Value::map_of([(S_DERRS.to_string(), errs.clone())]),
        ]),
        Some(1),
    );

    let meta = match injdef.and_then(|d| d.meta.clone()) {
        Some(m) => m,
        None => Value::empty_map(),
    };
    let exact_cur = get_prop(&meta, &Value::str(S_BEXACT), Value::Bool(false));
    set_prop(meta.clone(), &Value::str(S_BEXACT), exact_cur);

    // A spec that names an unknown checker validates nothing.
    let errcount = |errs: &Value| errs.as_list().map(|l| l.borrow().len()).unwrap_or(0);
    let numerrs = errcount(&errs);
    checknames(spec, &store, &[], &errs, false);

    let out = if numerrs < errcount(&errs) {
        clone(data)
    } else {
        let td = InjectDef {
            meta: Some(meta),
            extra: Some(store),
            modify: Some(Rc::new(validation_modify) as Modify),
            handler: Some(Rc::new(validatehandler) as NativeFn),
            errs: Some(errs.clone()),
            ..Default::default()
        };
        transform(data, spec, Some(&td)).unwrap_or(Value::Noval)
    };

    let errlen = errs.as_list().map(|l| l.borrow().len()).unwrap_or(0);
    if errlen > 0 && !collect {
        let msgs: Vec<String> = errs
            .as_list()
            .map(|l| l.borrow().iter().map(js_string).collect())
            .unwrap_or_default();
        return Err(StructError {
            message: msgs.join(" | "),
        });
    }

    Ok(out)
}

// Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
const VALIDATE_NAMES: [&str; 10] = [
    "$TOP", "$SPEC", "$BT", "$DS", "$WHEN", "$ANNO", "$REF", "$FORMAT", "$APPLY", "$OPEN",
];

// Report each checker the spec names that validate lacks, and each misplaced
// $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
fn checknames(spec: &Value, store: &Value, path: &[String], errs: &Value, last: bool) {
    let push = |msg: String| {
        if let Value::List(l) = errs {
            l.borrow_mut().push(Value::Str(msg));
        }
    };

    if let Some(name) = refname(spec) {
        if unknownname(&name, store) {
            push(format!(
                "Unknown validator {name} at field {}.",
                pathify(&path_value(path), None, None)
            ));
        } else if "$REST" == name {
            push(restmsg(path, " must be the last element of an array."));
        }
        return;
    }

    let head = if is_list(spec) {
        refname(&lookup(spec, &Value::Num(0.0)))
    } else {
        None
    };
    if Some("$EXACT") == head.as_deref() {
        return;
    }

    if Some("$REST") == head.as_deref() {
        if !last {
            push(restmsg(path, " must be the last element of an array."));
        } else if 2 != size(spec) {
            push(restmsg(path, " must have exactly one spec."));
        }
        let mut kpath = path.to_vec();
        kpath.push("1".to_string());
        checknames(&lookup(spec, &Value::Num(1.0)), store, &kpath, errs, false);
        return;
    }

    let restkey = "`$REST`";
    if is_map(spec) && !lookup(spec, &Value::str("`$CHILD`")).is_noval() {
        if !lookup(spec, &Value::str(restkey)).is_noval() {
            push(restmsg(path, " cannot be used with $CHILD."));
        }
        if !lookup(spec, &Value::str("`$MATCH`")).is_noval() {
            push(format!(
                "The $MATCH validator at field {} cannot be used with $CHILD.",
                pathify(&path_value(path), None, None)
            ));
        }
    }

    let lastkey = is_list(spec).then(|| str_key(Value::Num((size(spec) - 1) as f64)));
    for key in keysof_vec(spec) {
        if is_map(spec) && restkey != key {
            checknames(&Value::str(key.clone()), store, path, errs, false);
        }
        let islast = lastkey.as_deref() == Some(key.as_str());
        let mut kpath = path.to_vec();
        kpath.push(key.clone());
        checknames(&lookup(spec, &Value::str(key)), store, &kpath, errs, islast);
    }
}

// The name a whole-string reference gives, when it is a checker name in any case.
fn refname(val: &Value) -> Option<String> {
    let Value::Str(s) = val else {
        return None;
    };
    let caps = R_INJECTION_FULL.captures(s)?;
    let name = caps[1].to_string();
    R_CHECKER_NAME
        .is_match(&name.to_uppercase())
        .then_some(name)
}

// Unknown: undefined and upper case, or a defined name in another case. Null disables a name.
fn unknownname(name: &str, store: &Value) -> bool {
    let known =
        |n: &str| VALIDATE_NAMES.contains(&n) || !lookup(store, &Value::str(n)).is_nullish();
    let upper = name.to_uppercase();
    !known(name) && (upper == name || known(&upper))
}

// The data value at a list directive's slot. The directive's own dparent was
// read with get_prop, which reports a stored null as absent.
fn slotval(inj: &Inj) -> Value {
    let prior = inj.borrow().prior.clone();
    match prior {
        None => inj.borrow().dparent.clone(),
        Some(p) => {
            let b = p.borrow();
            lookup(&b.dparent, &Value::str(b.key.clone()))
        }
    }
}

// JSON equality: numbers by value, lists in order, maps by key in any order.
fn deepequal(a: &Value, b: &Value) -> bool {
    let same = match (a, b) {
        (Value::List(x), Value::List(y)) => Rc::ptr_eq(x, y),
        (Value::Map(x), Value::Map(y)) => Rc::ptr_eq(x, y),
        (Value::Func(x), Value::Func(y)) => Rc::ptr_eq(x, y),
        _ => a == b,
    };
    if same {
        return true;
    }

    let atype = typify(a);
    if atype != typify(b) || 0 == ((T_LIST | T_MAP) as i64 & atype) {
        return false;
    }

    let akeys = keysof_vec(a);
    let bkeys = keysof_vec(b);
    if akeys.len() != bkeys.len() {
        return false;
    }

    akeys.iter().zip(bkeys.iter()).all(|(k, bk)| {
        let kv = Value::str(k.clone());
        k == bk && deepequal(&lookup(a, &kv), &lookup(b, &kv))
    })
}

// Every member val has is in out, unchanged. A member only out has is a
// default the spec supplied, and is ignored. So is the tag of a tagged
// record, which a closed spec passes over and does not give back.
fn keeps(val: &Value, out: &Value, tagged: bool) -> bool {
    if val.is_noval() {
        return true;
    }

    if 0 == ((T_LIST | T_MAP) as i64 & typify(val)) || is_list(val) != is_list(out) || !is_node(out)
    {
        return deepequal(val, out);
    }

    keysof_vec(val).into_iter().all(|k| {
        if tagged && S_DKEY == k {
            return true;
        }
        let kv = Value::str(k);
        keeps(&lookup(val, &kv), &lookup(out, &kv), false)
    })
}

// The keys of a data map that are its own. The $KEY that select tags a
// record with is not one of the record's, though a query can still name it.
fn ownkeys(inj: &Inj, val: &Value) -> Vec<String> {
    let keys = keysof_vec(val);
    let meta = inj.borrow().meta.clone();
    if tagged(&meta, val) {
        keys.into_iter().filter(|k| S_DKEY != k).collect()
    } else {
        keys
    }
}

// A value is the record select tagged when it equals the one meta holds.
// No part of a record equals the whole, so a map inside it never is.
fn tagged(meta: &Value, val: &Value) -> bool {
    let record = get_prop(meta, &Value::str(S_BKEY), Value::Noval);
    !record.is_noval() && has_key(val, &Value::str(S_DKEY)) && deepequal(val, &record)
}

// One value for each checker, so that a store shows whether it holds it still.
thread_local! {
    static CHECK_STRING: Value = Value::func(validate_string);
    static CHECK_TYPE: Value = Value::func(validate_type);
}

// The types each name takes that a trial can check by itself.
fn namedtype(name: &str) -> u32 {
    match name {
        "`$STRING`" => T_STRING,
        "`$NUMBER`" => T_NUMBER,
        "`$INTEGER`" => T_INTEGER,
        "`$DECIMAL`" => T_DECIMAL,
        "`$BOOLEAN`" => T_BOOLEAN,
        "`$NIL`" => T_NOVAL | T_NULL,
        "`$MAP`" => T_MAP,
        "`$LIST`" => T_LIST,
        "`$FUNCTION`" => T_FUNCTION,
        "`$INSTANCE`" => T_INSTANCE,
        _ => 0,
    }
}

// The types a spec takes when it is one type name, else 0, which is also the
// answer for a name the caller gave a checker.
fn nametype(spec: &Value, store: &Value) -> u32 {
    let name = match spec {
        Value::Str(name) if 0 < namedtype(name) => name,
        _ => return 0,
    };
    let own = if "`$STRING`" == name {
        CHECK_STRING.with(Value::clone)
    } else {
        CHECK_TYPE.with(Value::clone)
    };
    match (&own, &lookup(store, &Value::str(&name[1..name.len() - 1]))) {
        (Value::Func(a), Value::Func(b)) if Rc::ptr_eq(a, b) => namedtype(name),
        _ => 0,
    }
}

// A spec admits a value when validating the value against it finds no error
// and gives back the value as it is.
fn admits(val: &Value, spec: &Value, inj: &Inj, store: &Value, meta: Option<&Value>) -> bool {
    // A type name needs no validation, but for a node, a function and NaN.
    let namet = nametype(spec, store) as i64;
    if 0 < namet {
        if 0 == namet & typify(val) {
            return false;
        }
        match val {
            Value::Str(s) => return !s.is_empty(),
            Value::Noval | Value::Null | Value::Bool(_) => return true,
            Value::Num(n) if !n.is_nan() => return true,
            _ => {}
        }
    }

    let terrs = Value::empty_list();

    let vstore = match merge(
        &Value::list(vec![Value::empty_map(), store.clone()]),
        Some(1),
    ) {
        v @ Value::Map(_) => v,
        _ => Value::empty_map(),
    };
    set_prop(vstore.clone(), &Value::str(S_DTOP), val.clone());

    let meta = match meta {
        Some(m) => m.clone(),
        None => inj.borrow().meta.clone(),
    };
    let vd = InjectDef {
        extra: Some(vstore),
        errs: Some(terrs.clone()),
        meta: Some(meta.clone()),
        ..Default::default()
    };
    let out = validate(val, spec, Some(&vd)).unwrap_or(Value::Noval);

    let terrlen = terrs.as_list().map(|l| l.borrow().len()).unwrap_or(0);
    0 == terrlen && keeps(val, &out, tagged(&meta, val))
}

// A condition admits a value as a select query would: its maps are open and
// its literals are what the value has to equal.
fn admitsquery(val: &Value, cond: &Value, inj: &Inj, store: &Value) -> bool {
    let query = clone(cond);
    openquery(&query);

    let meta = merge(
        &Value::list(vec![Value::empty_map(), inj.borrow().meta.clone()]),
        Some(1),
    );
    set_prop(meta.clone(), &Value::str(S_BEXACT), Value::Bool(true));

    admits(val, &query, inj, store, Some(&meta))
}

// The bounds of a $NOF count, and the words for it, which are absent when
// the count is invalid. Without a max, the bound is the number of specs.
fn nofcount(count: &Value, numtvals: i64) -> (i64, i64, Option<String>) {
    let isnat =
        |n: &Value| 0 != (T_INTEGER as i64 & typify(n)) && n.as_num().is_some_and(|x| 0.0 <= x);
    let nat = |n: &Value| n.as_num().unwrap_or(0.0) as i64;

    if isnat(count) {
        let n = nat(count);
        let desc = if 0 == n {
            "none".to_string()
        } else {
            format!("exactly {n}")
        };
        return (n, n, Some(desc));
    }

    let min = lookup(count, &Value::str("min"));
    let max = lookup(count, &Value::str("max"));

    let valid = is_map(count)
        && 0 < size(count)
        && size(count) == i64::from(!min.is_noval()) + i64::from(!max.is_noval())
        && (min.is_noval() || isnat(&min))
        && (max.is_noval() || isnat(&max))
        && (min.is_noval() || max.is_noval() || nat(&min) <= nat(&max));

    if !valid {
        return (0, 0, None);
    }

    let lo = if min.is_noval() { 0 } else { nat(&min) };
    let hi = if max.is_noval() { numtvals } else { nat(&max) };

    let desc = if max.is_noval() {
        format!("at least {lo}")
    } else if 0 == hi {
        "none".to_string()
    } else if min.is_noval() {
        format!("at most {hi}")
    } else if lo == hi {
        format!("exactly {lo}")
    } else {
        format!("{lo} to {hi}")
    };

    (lo, hi, Some(desc))
}

// ---- select ----------------------------------------------------------

/// Text beside text compares as text, in the order of UTF-16, and anything
/// else as numbers. NaN has no order.
fn js_order(a: &Value, b: &Value) -> Option<Ordering> {
    match (a, b) {
        (Value::Str(x), Value::Str(y)) => Some(x.encode_utf16().cmp(y.encode_utf16())),
        _ => js_to_number(a).partial_cmp(&js_to_number(b)),
    }
}

fn select_subvalidate(point: &Value, term: &Value, store: &Value, meta: &Value) -> bool {
    let vstore = match merge(
        &Value::list(vec![Value::empty_map(), store.clone()]),
        Some(1),
    ) {
        v @ Value::Map(_) => v,
        _ => Value::empty_map(),
    };
    set_prop(vstore.clone(), &Value::str(S_DTOP), point.clone());
    let terrs = Value::empty_list();
    let vd = InjectDef {
        extra: Some(vstore),
        errs: Some(terrs.clone()),
        meta: Some(meta.clone()),
        ..Default::default()
    };
    let _ = validate(point, term, Some(&vd));
    terrs
        .as_list()
        .map(|l| l.borrow().is_empty())
        .unwrap_or(true)
}

fn select_and(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    if inj.borrow().mode != M_KEYPRE {
        return Value::Noval;
    }
    let (key, parent, path, nodes, meta) = {
        let b = inj.borrow();
        (
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
            b.meta.clone(),
        )
    };
    let terms: Vec<Value> = lookup(&parent, &Value::str(key))
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let ppath = slice_str_vec(&path, Some(-1), None);
    let point = get_path_inj(store, &path_value(&ppath), None);
    for term in &terms {
        if !select_subvalidate(&point, term, store, &meta) {
            errs_push(
                inj,
                format!(
                    "AND:{}{}{} fail:{}",
                    pathify(&path_value(&ppath), None, None),
                    S_VIZ,
                    stringify(&point, None, false),
                    stringify(&Value::list(terms.clone()), None, false)
                ),
            );
        }
    }
    let gkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let nlen = nodes.len();
    if nlen >= 2 {
        set_prop(nodes[nlen - 2].clone(), &Value::str(gkey), point);
    }
    Value::Noval
}

fn select_or(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    if inj.borrow().mode != M_KEYPRE {
        return Value::Noval;
    }
    let (key, parent, path, nodes, meta) = {
        let b = inj.borrow();
        (
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
            b.meta.clone(),
        )
    };
    let terms: Vec<Value> = lookup(&parent, &Value::str(key))
        .as_list()
        .map(|l| l.borrow().clone())
        .unwrap_or_default();
    let ppath = slice_str_vec(&path, Some(-1), None);
    let point = get_path_inj(store, &path_value(&ppath), None);
    for term in &terms {
        if select_subvalidate(&point, term, store, &meta) {
            let gkey = path
                .get(path.len().saturating_sub(2))
                .cloned()
                .unwrap_or_default();
            let nlen = nodes.len();
            if nlen >= 2 {
                set_prop(nodes[nlen - 2].clone(), &Value::str(gkey), point);
            }
            return Value::Noval;
        }
    }
    errs_push(
        inj,
        format!(
            "OR:{}{}{} fail:{}",
            pathify(&path_value(&ppath), None, None),
            S_VIZ,
            stringify(&point, None, false),
            stringify(&Value::list(terms.clone()), None, false)
        ),
    );
    Value::Noval
}

fn select_not(inj: &Inj, _v: &Value, _r: &str, store: &Value) -> Value {
    if inj.borrow().mode != M_KEYPRE {
        return Value::Noval;
    }
    let (key, parent, path, nodes, meta) = {
        let b = inj.borrow();
        (
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
            b.meta.clone(),
        )
    };
    let term = lookup(&parent, &Value::str(key));
    let ppath = slice_str_vec(&path, Some(-1), None);
    let point = get_path_inj(store, &path_value(&ppath), None);
    if select_subvalidate(&point, &term, store, &meta) {
        errs_push(
            inj,
            format!(
                "NOT:{}{}{} fail:{}",
                pathify(&path_value(&ppath), None, None),
                S_VIZ,
                stringify(&point, None, false),
                stringify(&term, None, false)
            ),
        );
    }
    let gkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let nlen = nodes.len();
    if nlen >= 2 {
        set_prop(nodes[nlen - 2].clone(), &Value::str(gkey), point);
    }
    Value::Noval
}

fn select_cmp(inj: &Inj, v: &Value, r: &str, store: &Value) -> Value {
    // The list form of $LIKE is validate's checker; the key form is this operator.
    if M_VAL == inj.borrow().mode && "$LIKE" == r {
        return validate_like(inj, v, r, store);
    }

    if inj.borrow().mode != M_KEYPRE {
        return Value::Noval;
    }
    let (key, parent, path, nodes) = {
        let b = inj.borrow();
        (
            b.key.clone(),
            b.parent.clone(),
            b.path.clone(),
            b.nodes.clone(),
        )
    };
    let term = lookup(&parent, &Value::str(key));
    let gkey = path
        .get(path.len().saturating_sub(2))
        .cloned()
        .unwrap_or_default();
    let ppath = slice_str_vec(&path, Some(-1), None);
    let point = get_path_inj(store, &path_value(&ppath), None);

    let pass = match r {
        "$GT" => js_order(&point, &term).is_some_and(Ordering::is_gt),
        "$LT" => js_order(&point, &term).is_some_and(Ordering::is_lt),
        "$GTE" => js_order(&point, &term).is_some_and(Ordering::is_ge),
        "$LTE" => js_order(&point, &term).is_some_and(Ordering::is_le),
        "$LIKE" => {
            let pat = term.as_str().unwrap_or("").to_string();
            crate::re::Regex::new(&pat)
                .map(|re| re.is_match(&stringify(&point, None, false)))
                .unwrap_or(false)
        }
        _ => false,
    };

    if pass {
        let nlen = nodes.len();
        if nlen >= 2 {
            set_prop(nodes[nlen - 2].clone(), &Value::str(gkey), point);
        }
    } else {
        errs_push(
            inj,
            format!(
                "CMP: {}{}{} fail:{} {}",
                pathify(&path_value(&ppath), None, None),
                S_VIZ,
                stringify(&point, None, false),
                r,
                stringify(&term, None, false)
            ),
        );
    }
    Value::Noval
}

pub fn select(children: &Value, query: &Value) -> Value {
    if !is_node(children) {
        return Value::empty_list();
    }

    let child_list: Vec<Value> = match children {
        Value::Map(_) => items_vec(children)
            .into_iter()
            .map(|(k, v)| {
                set_prop(v.clone(), &Value::str(S_DKEY), Value::str(k));
                v
            })
            .collect(),
        Value::List(_) => items_vec(children)
            .into_iter()
            .map(|(k, v)| {
                set_prop(
                    v.clone(),
                    &Value::str(S_DKEY),
                    Value::Num(k.parse::<f64>().unwrap_or(f64::NAN)),
                );
                v
            })
            .collect(),
        _ => return Value::empty_list(),
    };

    let extra = Value::map_of([
        ("$AND".to_string(), Value::func(select_and)),
        ("$OR".to_string(), Value::func(select_or)),
        ("$NOT".to_string(), Value::func(select_not)),
        ("$GT".to_string(), Value::func(select_cmp)),
        ("$LT".to_string(), Value::func(select_cmp)),
        ("$GTE".to_string(), Value::func(select_cmp)),
        ("$LTE".to_string(), Value::func(select_cmp)),
        ("$LIKE".to_string(), Value::func(select_cmp)),
    ]);
    let meta = Value::map_of([(S_BEXACT.to_string(), Value::Bool(true))]);

    let q = clone(query);

    openquery(&q);

    let mut results: Vec<Value> = Vec::new();
    for child in &child_list {
        // The record whose $KEY is the tag, and no key of its own.
        set_prop(meta.clone(), &Value::str(S_BKEY), child.clone());

        let errs = Value::empty_list();
        let vd = InjectDef {
            errs: Some(errs.clone()),
            meta: Some(meta.clone()),
            extra: Some(extra.clone()),
            ..Default::default()
        };
        let _ = validate(child, &clone(&q), Some(&vd));
        if errs
            .as_list()
            .map(|l| l.borrow().is_empty())
            .unwrap_or(true)
        {
            results.push(child.clone());
        }
    }
    Value::list(results)
}

// Open every map in a select query, so a child may hold keys the query does
// not name, but leave a directive's literals as written: what $EXACT
// compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
// maps $MATCH and $DEFS hold are not specs, though their members are.
fn openquery(q: &Value) {
    if is_map(q) {
        let cur = get_prop(q, &Value::str(S_BOPEN), Value::Bool(true));
        set_prop(q.clone(), &Value::str(S_BOPEN), cur);
        for (key, v) in items_vec(q) {
            let holder = ("`$MATCH`" == key || "`$DEFS`" == key) && is_map(&v);
            if holder {
                for (_, hv) in items_vec(&v) {
                    openquery(&hv);
                }
            } else {
                openquery(&v);
            }
        }
    } else if let Value::List(l) = q {
        let elems = l.borrow().clone();
        let head = elems.first().and_then(Value::as_str);
        let exact = Some(S_BEXACT) == head;
        let bounded = matches!(head, Some("`$NOF`" | "`$LEN`" | "`$RANGE`" | "`$CONTAINS`"));
        for (i, v) in elems.iter().enumerate() {
            if 0 == i || !(exact || (bounded && 1 == i)) {
                openquery(v);
            }
        }
    }
}

// ---------------------------------------------------------------------
// condense
// ---------------------------------------------------------------------

const CONDENSE_MAP: f64 = 0.0;
const CONDENSE_LIST: f64 = 1.0;
const CONDENSE_STR: f64 = 2.0;
const CONDENSE_NUM: f64 = 3.0;
const CONDENSE_TRUE: f64 = 4.0;
const CONDENSE_FALSE: f64 = 5.0;
const CONDENSE_NULL: f64 = 6.0;

/// `condense(val)` — any JSON-shaped node as a sorted symbol table and a table
/// of shared nodes. Pure: the same input always produces a byte-identical
/// result, on every port.
pub fn condense(val: &Value) -> Value {
    // Pass one: every distinct map key and string value, once, sorted. Byte
    // order is code-point order in UTF-8.
    fn collect(n: &Value, symset: &mut BTreeSet<String>) {
        match n {
            Value::Map(m) => {
                for (k, v) in m.borrow().iter() {
                    symset.insert(k.clone());
                    collect(v, symset);
                }
            }
            Value::List(l) => {
                for v in l.borrow().iter() {
                    collect(v, symset);
                }
            }
            Value::Str(s) => {
                symset.insert(s.clone());
            }
            _ => {}
        }
    }

    // Pass two: build post-order, interning on the encoding. Children are built
    // first, so identical subtrees are one node by the time a parent refers to
    // them.
    fn build(
        n: &Value,
        symid: &HashMap<&str, f64>,
        node: &mut Vec<Value>,
        seen: &mut HashMap<String, usize>,
    ) -> usize {
        let enc: Vec<f64> = match n {
            Value::Map(m) => {
                let m = m.borrow();
                let mut enc = vec![CONDENSE_MAP];
                // keysof sorts by byte, which is code-point order in UTF-8, so
                // the key ids ascend and lookup can bisect.
                for k in keysof_vec(n) {
                    enc.push(symid[k.as_str()]);
                    enc.push(build(&m[k.as_str()], symid, node, seen) as f64);
                }
                enc
            }
            Value::List(l) => {
                let mut enc = vec![CONDENSE_LIST];
                for v in l.borrow().iter() {
                    enc.push(build(v, symid, node, seen) as f64);
                }
                enc
            }
            Value::Str(s) => vec![CONDENSE_STR, symid[s.as_str()]],
            Value::Num(x) => vec![CONDENSE_NUM, *x],
            Value::Bool(true) => vec![CONDENSE_TRUE],
            Value::Bool(false) => vec![CONDENSE_FALSE],
            _ => vec![CONDENSE_NULL],
        };

        // The kind leads every encoding, so a string node and a number node
        // never share a key.
        let enckey = enc
            .iter()
            .map(|x| num_to_string(*x))
            .collect::<Vec<_>>()
            .join(",");
        if let Some(&hit) = seen.get(&enckey) {
            return hit;
        }
        let idx = node.len();
        node.push(Value::list(enc.into_iter().map(Value::Num).collect()));
        seen.insert(enckey, idx);
        idx
    }

    let mut symset = BTreeSet::new();
    collect(val, &mut symset);
    let sym: Vec<String> = symset.into_iter().collect();
    let symid: HashMap<&str, f64> = sym
        .iter()
        .enumerate()
        .map(|(i, s)| (s.as_str(), i as f64))
        .collect();

    let mut node: Vec<Value> = Vec::new();
    let mut seen: HashMap<String, usize> = HashMap::new();
    let root = build(val, &symid, &mut node, &mut seen);

    let mut out = OrderedMap::new();
    out.insert(S_condense.to_string(), Value::Num(CONDENSE_VERSION));
    out.insert(
        S_condsym.to_string(),
        Value::list(sym.iter().cloned().map(Value::Str).collect()),
    );
    out.insert(S_condnode.to_string(), Value::list(node));
    out.insert(S_condroot.to_string(), Value::Num(root as f64));
    Value::map(out)
}

/// A kind, symbol id or node index read from an encoding, or -1 for anything
/// but a non-negative integer.
fn condense_index(v: &Value) -> i64 {
    match v {
        Value::Num(n) if is_integer_f64(*n) && 0.0 <= *n => *n as i64,
        _ => -1,
    }
}

/// Element `i` of a list, or `Noval`. Unlike `lookup`, a negative index
/// counts from nowhere.
fn condense_at(list: &Value, i: i64) -> Value {
    let found = match list {
        Value::List(l) if 0 <= i => l.borrow().get(i as usize).cloned(),
        _ => None,
    };
    found.unwrap_or(Value::Noval)
}

fn condense_root(cond: &Value) -> i64 {
    condense_index(&lookup(cond, &Value::str(S_condroot)))
}

/// The encoding of node `idx`, or `Noval` when there is no such node.
fn condense_enc(cond: &Value, idx: i64) -> Value {
    condense_at(&lookup(cond, &Value::str(S_condnode)), idx)
}

/// Resolve a symbol to its id by bisecting the sorted symbol table. -1 when
/// the string occurs nowhere in the structure, which is itself a fast negative
/// answer for a key lookup.
fn condense_sym_id(cond: &Value, key: &str) -> i64 {
    let sym = lookup(cond, &Value::str(S_condsym));
    let Value::List(sym) = &sym else {
        return -1;
    };
    let sym = sym.borrow();
    let mut lo: i64 = 0;
    let mut hi: i64 = sym.len() as i64 - 1;
    while lo <= hi {
        let mid = (lo + hi) >> 1;
        match sym[mid as usize].as_str() {
            Some(s) if s == key => return mid,
            Some(s) if s < key => lo = mid + 1,
            _ => hi = mid - 1,
        }
    }
    -1
}

/// The node index of `key` inside node `idx`, or -1. Touches only this node.
fn condense_child(cond: &Value, idx: i64, key: &Value) -> i64 {
    let enc = condense_enc(cond, idx);
    let Value::List(enc) = &enc else {
        return -1;
    };
    if !matches!(key, Value::Str(_) | Value::Num(_)) {
        return -1;
    }
    let enc = enc.borrow();
    let kind = enc.first().and_then(Value::as_num);

    if Some(CONDENSE_MAP) == kind {
        let symid = condense_sym_id(cond, &js_string(key));
        if 0 > symid {
            return -1;
        }
        // Pairs live at [1,2], [3,4], ... with keys ascending: bisect the pairs.
        let mut lo: i64 = 0;
        let mut hi: i64 = (enc.len() as i64 - 1) / 2 - 1;
        while lo <= hi {
            let mid = (lo + hi) >> 1;
            let k = condense_index(&enc[(1 + mid * 2) as usize]);
            if k == symid {
                return condense_index(&enc[(2 + mid * 2) as usize]);
            }
            if k < symid {
                lo = mid + 1;
            } else {
                hi = mid - 1;
            }
        }
        return -1;
    }

    if Some(CONDENSE_LIST) == kind {
        return match list_key(key).and_then(|i| usize::try_from(i).ok()) {
            Some(i) if i < enc.len() - 1 => condense_index(&enc[1 + i]),
            _ => -1,
        };
    }

    -1
}

/// Walk a path from a starting node, returning the node index or -1.
fn condense_resolve(cond: &Value, idx: i64, path: &Value) -> i64 {
    let parts: Vec<Value> = match path {
        Value::List(l) => l.borrow().clone(),
        Value::Str(s) if s.is_empty() => Vec::new(),
        Value::Str(s) => s.split('.').map(Value::str).collect(),
        Value::Noval | Value::Null => Vec::new(),
        other => vec![Value::str(js_string(other))],
    };

    let mut at = idx;
    for part in &parts {
        if 0 > at {
            return -1;
        }
        if matches!(part, Value::Str(s) if s.is_empty()) {
            continue;
        }
        at = condense_child(cond, at, part);
    }
    at
}

/// Node `idx` as a fresh tree, `Noval` when there is no such node. Every
/// materialisation is independent, even where the condensed form shares a node.
fn condense_materialise(cond: &Value, idx: i64) -> Value {
    fn rebuild(sym: &Value, node: &Value, i: i64) -> Value {
        let enc = condense_at(node, i);
        let Value::List(enc) = &enc else {
            return if enc.is_nullish() {
                Value::Noval
            } else {
                Value::Null
            };
        };
        let enc = enc.borrow();
        let kind = enc.first().and_then(Value::as_num);
        let arg = |j: usize| enc.get(j).cloned().unwrap_or(Value::Noval);

        if Some(CONDENSE_MAP) == kind {
            let mut out = OrderedMap::new();
            for j in (1..enc.len()).step_by(2) {
                out.insert(
                    js_string(&condense_at(sym, condense_index(&enc[j]))),
                    rebuild(sym, node, condense_index(&arg(j + 1))),
                );
            }
            return Value::map(out);
        }
        if Some(CONDENSE_LIST) == kind {
            return Value::list(
                enc.iter()
                    .skip(1)
                    .map(|e| rebuild(sym, node, condense_index(e)))
                    .collect(),
            );
        }
        if Some(CONDENSE_STR) == kind {
            return condense_at(sym, condense_index(&arg(1)));
        }
        if Some(CONDENSE_NUM) == kind {
            return arg(1);
        }
        if Some(CONDENSE_TRUE) == kind {
            return Value::Bool(true);
        }
        if Some(CONDENSE_FALSE) == kind {
            return Value::Bool(false);
        }
        Value::Null
    }

    let sym = lookup(cond, &Value::str(S_condsym));
    let node = lookup(cond, &Value::str(S_condnode));
    if 0 > idx {
        Value::Noval
    } else {
        rebuild(&sym, &node, idx)
    }
}

/// `expand(cond)` — the value a condensed structure stands for. Any other
/// value comes back unchanged, so a caller holding either shape can call it.
pub fn expand(cond: &Value) -> Value {
    if !is_condensed(cond) {
        return cond.clone();
    }
    condense_materialise(cond, condense_root(cond))
}

/// The keys of node `idx`, without materialising any of its values.
fn condense_keys(cond: &Value, idx: i64) -> Value {
    let enc = condense_enc(cond, idx);
    let Value::List(enc) = &enc else {
        return Value::empty_list();
    };
    let enc = enc.borrow();
    let kind = enc.first().and_then(Value::as_num);

    if Some(CONDENSE_MAP) == kind {
        let sym = lookup(cond, &Value::str(S_condsym));
        return Value::list(
            enc.iter()
                .skip(1)
                .step_by(2)
                .map(|k| condense_at(&sym, condense_index(k)))
                .collect(),
        );
    }
    if Some(CONDENSE_LIST) == kind {
        return Value::list(
            (1..enc.len())
                .map(|j| Value::str((j - 1).to_string()))
                .collect(),
        );
    }
    Value::empty_list()
}

/// A cursor into a condensed structure. Reads resolve by integer index and
/// touch only the nodes on the path, so the cost of a lookup follows path depth
/// and result size, never total structure size.
#[derive(Clone)]
pub struct CondenseView {
    cond: Value,
    start: i64,
    refmemo: Value,
}

/// `condenseview(cond, idx?, memo?)` — a cursor at node `idx`, else at the
/// root of `cond`.
pub fn condense_view(cond: &Value, idx: Option<i64>, memo: Option<&Value>) -> CondenseView {
    let start = match idx {
        Some(i) => i,
        None if is_condensed(cond) => condense_root(cond),
        None => -1,
    };

    // Shared materialisations, handed out only by `ref`. Threaded through `at`,
    // so every cursor into one structure shares one memo.
    let refmemo = match memo {
        Some(m) if !m.is_nullish() => m.clone(),
        _ => Value::empty_map(),
    };

    CondenseView {
        cond: cond.clone(),
        start,
        refmemo,
    }
}

impl CondenseView {
    /// The value at `path`, materialised: a container comes back as an
    /// independent copy.
    pub fn get(&self, path: &Value) -> Value {
        condense_materialise(&self.cond, condense_resolve(&self.cond, self.start, path))
    }

    /// The key names at `path`, with no value decoded.
    pub fn keys(&self, path: &Value) -> Value {
        let at = condense_resolve(&self.cond, self.start, path);
        if 0 > at {
            Value::empty_list()
        } else {
            condense_keys(&self.cond, at)
        }
    }

    pub fn has(&self, path: &Value) -> bool {
        0 <= condense_resolve(&self.cond, self.start, path)
    }

    /// A cursor at `path`, sharing this view's memo. Nothing is decoded.
    pub fn at(&self, path: &Value) -> CondenseView {
        let idx = condense_resolve(&self.cond, self.start, path);
        condense_view(&self.cond, Some(idx), Some(&self.refmemo))
    }

    pub fn value(&self) -> Value {
        condense_materialise(&self.cond, self.start)
    }

    pub fn size(&self) -> i64 {
        let enc = condense_enc(&self.cond, self.start);
        let Value::List(enc) = &enc else {
            return 0;
        };
        let enc = enc.borrow();
        let len = enc.len() as i64;
        let kind = enc.first().and_then(Value::as_num);
        if Some(CONDENSE_MAP) == kind {
            (len - 1) / 2
        } else if Some(CONDENSE_LIST) == kind {
            len - 1
        } else {
            0
        }
    }

    pub fn exists(&self) -> bool {
        0 <= self.start
    }

    /// Unlike `value` and `get`, a SHARED materialisation: the same node every
    /// time for the same index, across views sharing the memo. Mutating it
    /// changes what every other such reader sees.
    pub fn r#ref(&self) -> Value {
        let k = Value::str(self.start.to_string());
        if lookup(&self.refmemo, &k).is_noval() {
            set_prop(
                self.refmemo.clone(),
                &k,
                condense_materialise(&self.cond, self.start),
            );
        }
        lookup(&self.refmemo, &k)
    }
}

// keep `Injection::has_handler` referenced (used once staging is complete)
#[allow(dead_code)]
fn _keepalive() {
    let _ = Injection::has_handler(None);
    let _ = inject_child as fn(Value, &Value, &Inj) -> Inj;
}
