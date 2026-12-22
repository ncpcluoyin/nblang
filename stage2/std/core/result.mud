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

export ok, err, is_ok, is_err, unwrap_or;
