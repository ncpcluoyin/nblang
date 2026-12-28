;; std/core/source.mud — `Source<Item>` 拉取 / 迭代约定（与 `Sink<Item>` 对称）
;;
;;   let Source<Item> = trait[
;;     next: fn(Self) -> Option<Item>,
;;   ];
;;
;; 提供对整数区间 `Range`、`vec<T>`、`arr<T>`、`str`、`io.Stream` 的统一拉取封装，
;; 并可与 `|>`、`flow<Ctx>[...]`、`vec<T>` / `io.stdout <| ...` 串成完整数据流。

import [
  "std/core/option",
  "std/core/vec",
  "std/core/array",
  "std/core/string",
  "std/core/io",
];

let Source<Item> = trait[
  next: fn(Self) -> Option<Item>,
];

let RangeSource<type> = record[
  cur: int,
  end: int,
  step: int,
  Source<int>: impl[
    next: lmb (self)<Option<int>> {
      if self.step == 0 { return option.none() };
      if self.step > 0 {
        if self.cur >= self.end { return option.none() };
        let v = self.cur;
        self.cur = self.cur + self.step;
        return option.some(v)
      };
      if self.cur < self.end { return option.none() };
      let v = self.cur;
      self.cur = self.cur + self.step;
      option.some(v)
    },
  ],
];

let range = lmb (let start<int>, let end<int>)<RangeSource> {
  record[ cur: start, end: end, step: 1 ]
};

let range_step = lmb (let start<int>, let end<int>, let step<int>)<RangeSource> {
  if step < 0 {
    return record[ cur: end - 1, end: start, step: step ]
  };
  record[ cur: start, end: end, step: step ]
};

let VecSource<T><type> = record[
  data: vec<T>,
  idx: int,
];

let from_vec = lmb<T>(let data<vec<T>>)<VecSource<T>> {
  record[ data: data, idx: 0 ]
};

let next_vec = lmb<T>(let self<VecSource<T>>)<Option<T>> {
  if self.idx >= vec.len(self.data) { return option.none() };
  let v = vec.get(self.data, self.idx);
  self.idx = self.idx + 1;
  option.some(v)
};

let ArrSource<T><type> = record[
  data: arr<T>,
  idx: int,
];

let next_arr = lmb<T>(let self<ArrSource<T>>)<Option<T>> {
  if self.idx >= array.len(self.data) { return option.none() };
  let v = array.at(self.data, self.idx);
  self.idx = self.idx + 1;
  option.some(v)
};

let from_arr = lmb<T>(let data<arr<T>>)<ArrSource<T>> {
  record[ data: data, idx: 0 ]
};

let StrSource<type> = record[
  text: str,
  idx: int,
  len: int,
  Source<str>: impl[
    next: lmb (self)<Option<str>> {
      if self.idx >= self.len { return option.none() };
      let ch = string.slice(self.text, self.idx, self.idx + 1);
      self.idx = self.idx + 1;
      option.some(ch)
    },
  ],
];

let from_str = lmb (let text<str>)<StrSource> {
  record[ text: text, idx: 0, len: array.len(text) ]
};

let StreamLineSource<type> = record[
  stream: record[fd: int],
  Source<str>: impl[
    next: lmb (self)<Option<str>> {
      io.read_line_opt(self.stream)
    },
  ],
];

let from_stream = lmb (let s<record[fd: int]>)<StreamLineSource> {
  record[ stream: s ]
};

let collect_int = lmb (let src<RangeSource>)<vec<int>> {
  let out<vec<int>> = vec.new();
  var done = 0;
  while done == 0 {
    let nxt<Option<int>> = src.next();
    if option.is_none(nxt) { done = 1 }
    else { out <| option.unwrap(nxt) }
  };
  out
};

let collect_lines = lmb (let src<StreamLineSource>)<vec<str>> {
  let out<vec<str>> = vec.new();
  var done = 0;
  while done == 0 {
    let nxt<Option<str>> = src.next();
    if option.is_none(nxt) { done = 1 }
    else { out <| option.unwrap(nxt) }
  };
  out
};

export Source, RangeSource, VecSource, ArrSource, StrSource, StreamLineSource,
       range, range_step, from_vec, from_arr, from_str, from_stream,
       next_vec, next_arr, collect_int, collect_lines;
