let panic = c_bind_func("nb_panic", [value], none);
let option = import("std/core/option");
;; Result<T, E>：泛型标签联合 Ok/Err 及其基础组合子。
enum Result<T, E> {
  Ok = 0 { value: T },
  Err = 1 { error: E },
}

let ok = lmb<T, E>(let value<T>)<Result<T, E>> {
  record[k: 0, value: value]
};

let err = lmb<T, E>(let error<E>)<Result<T, E>> {
  record[k: 1, error: error]
};

let is_ok = lmb<T, E>(let r<Result<T, E>>)<int> {
  if r.k == 0 { 1 } else { 0 }
};

let is_err = lmb<T, E>(let r<Result<T, E>>)<int> {
  if r.k == 1 { 1 } else { 0 }
};

let unwrap_or = lmb<T, E>(let r<Result<T, E>>, let default<T>)<T> {
  if r.k == 0 { r.value } else { default }
};

let unwrap_or_else = lmb<T, E>(let r<Result<T, E>>, let f<fn() -> T>)<T> {
  if r.k == 0 { r.value } else { f() }
};

let map = lmb<T, E, U>(let r<Result<T, E>>, let f<fn(T) -> U>)<Result<U, E>> {
  if r.k == 0 {
    ok<U, E>(f(r.value))
  } else {
    err<U, E>(r.error)
  }
};

let map_err = lmb<T, E, F>(let r<Result<T, E>>, let f<fn(E) -> F>)<Result<T, F>> {
  if r.k == 0 {
    ok<T, F>(r.value)
  } else {
    err<T, F>(f(r.error))
  }
};

let and_then = lmb<T, E, U>(let r<Result<T, E>>, let f<fn(T) -> Result<U, E>>)<Result<U, E>> {
  if r.k == 0 { f(r.value) } else { err<U, E>(r.error) }
};

let or_else = lmb<T, E>(let r<Result<T, E>>, let f<fn(E) -> Result<T, E>>)<Result<T, E>> {
  if r.k == 0 { r } else { f(r.error) }
};

let or_with = lmb<T, E>(let r<Result<T, E>>, let other<Result<T, E>>)<Result<T, E>> {
  if r.k == 0 { r } else { other }
};

let unwrap = lmb<T, E>(let r<Result<T, E>>)<T> {
  if r.k == 0 { r.value } else { panic("result: unwrap on err")<T> }
};

let expect = lmb<T, E>(let r<Result<T, E>>, let msg<str>)<T> {
  if r.k == 0 { r.value } else { panic(msg)<T> }
};

let unwrap_err = lmb<T, E>(let r<Result<T, E>>)<E> {
  if r.k == 1 { r.error } else { panic("result: unwrap_err on ok")<E> }
};

let to_option = lmb<T, E>(let r<Result<T, E>>)<Option<T>> {
  if r.k == 0 { option.some(r.value) } else { option.none() }
};

let from_option = lmb<T, E>(let o<Option<T>>, let error<E>)<Result<T, E>> {
  if o.has == 0 { err<T, E>(error) } else { ok<T, E>(o.value) }
};

let map_or = lmb<T, E, U>(let r<Result<T, E>>, let default<U>, let f<fn(T) -> U>)<U> {
  if r.k == 0 { f(r.value) } else { default }
};

let map_or_else = lmb<T, E, U>(let r<Result<T, E>>, let on_err<fn(E) -> U>, let f<fn(T) -> U>)<U> {
  if r.k == 0 { f(r.value) } else { on_err(r.error) }
};

export ok, err, is_ok, is_err, unwrap, expect, unwrap_err,
       unwrap_or, unwrap_or_else, map, map_err, and_then,
       or_else, or_with, map_or, map_or_else, to_option, from_option,
       to_array, contains, flatten;

let to_array = lmb<T, E>(let r<Result<T, E>>)<arr<T>> {
  if r.k == 0 { [r.value] } else { [] }
};

let contains = lmb<T, E>(let r<Result<T, E>>, let v<T>)<int> {
  if r.k == 0 {
    if r.value == v { 1 } else { 0 }
  } else {
    0
  }
};

let flatten = lmb<T, E>(let r<Result<Result<T, E>, E>>)<Result<T, E>> {
  if r.k == 0 { r.value } else { err<T, E>(r.error) }
};
