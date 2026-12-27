;; AST 节点 kind 的整数枚举（-ast 输出通过 kind_name 还原名字）。
let K_ARM = 1;
let K_ARRAY = 2;
let K_ASSIGN = 3;
let K_BINARY = 4;
let K_BIND_ALLOC = 5;
let K_BIND_DEREF = 6;
let K_BIND_DEREF_SET = 7;
let K_BIND_FIELD = 8;
let K_BIND_FIELD_SET = 9;
let K_BIND_FUNC = 10;
let K_BIND_VALUE = 11;
let K_BLOCK = 12;
let K_BREAK = 13;
let K_CALL = 14;
let K_CAST = 15;
let K_COMPARE = 16;
let K_CONTINUE = 17;
let K_EXPR_STMT = 18;
let K_FIELD = 19;
let K_FLOAT = 20;
let K_FOR = 21;
let K_IF = 22;
let K_IMPORT = 23;
let K_INDEX = 24;
let K_INT = 25;
let K_LAMBDA = 26;
let K_LET = 27;
let K_LOGICAL = 28;
let K_MATCH = 29;
let K_NULL = 30;
let K_RECORD = 31;
let K_RETURN = 32;
let K_STR = 33;
let K_SYM = 34;
let K_TYPE = 35;
let K_UNARY = 36;
let K_VAR = 37;
let K_WHILE = 38;
let K_WILD = 39;
let K_ENUM_DECL = 40;
let K_TYPE_ALIAS = 41;
let K_TRAIT_DECL = 42;
let K_IMPL_DECL = 43;

let kind_name = lmb (let k<int>)<str> {
  if k == K_ARM { return "Arm" };
  if k == K_ARRAY { return "Array" };
  if k == K_ASSIGN { return "Assign" };
  if k == K_BINARY { return "Binary" };
  if k == K_BIND_ALLOC { return "BindAlloc" };
  if k == K_BIND_DEREF { return "BindDeref" };
  if k == K_BIND_DEREF_SET { return "BindDerefSet" };
  if k == K_BIND_FIELD { return "BindField" };
  if k == K_BIND_FIELD_SET { return "BindFieldSet" };
  if k == K_BIND_FUNC { return "BindFunc" };
  if k == K_BIND_VALUE { return "BindValue" };
  if k == K_BLOCK { return "Block" };
  if k == K_BREAK { return "Break" };
  if k == K_CALL { return "Call" };
  if k == K_CAST { return "Cast" };
  if k == K_COMPARE { return "Compare" };
  if k == K_CONTINUE { return "Continue" };
  if k == K_EXPR_STMT { return "ExprStmt" };
  if k == K_FIELD { return "Field" };
  if k == K_FLOAT { return "Float" };
  if k == K_FOR { return "For" };
  if k == K_IF { return "If" };
  if k == K_IMPORT { return "Import" };
  if k == K_INDEX { return "Index" };
  if k == K_INT { return "Int" };
  if k == K_LAMBDA { return "Lambda" };
  if k == K_LET { return "Let" };
  if k == K_LOGICAL { return "Logical" };
  if k == K_MATCH { return "Match" };
  if k == K_NULL { return "Null" };
  if k == K_RECORD { return "Record" };
  if k == K_RETURN { return "Return" };
  if k == K_STR { return "Str" };
  if k == K_SYM { return "Sym" };
  if k == K_TYPE { return "Type" };
  if k == K_UNARY { return "Unary" };
  if k == K_VAR { return "Var" };
  if k == K_WHILE { return "While" };
  if k == K_WILD { return "Wild" };
  if k == K_ENUM_DECL { return "EnumDecl" };
  if k == K_TYPE_ALIAS { return "TypeAlias" };
  if k == K_TRAIT_DECL { return "TraitDecl" };
  if k == K_IMPL_DECL { return "ImplDecl" };
  "?"
};

enum NodeType {
  Type = 35 { name: str, args: arr<NodeType>, fields: arr<record[name:str, type:NodeType]>, nullable: int },
}

enum Node {
  Array = 2 { line: int, col: int, elements: arr<Node> },
  Assign = 3 { line: int, col: int, target: Node, value: Node },
  Binary = 4 { line: int, col: int, op: str, l: Node, r: Node },
  BindAlloc = 5 { line: int, col: int, ctype: str },
  BindDeref = 6 { line: int, col: int, ctype: str, role: str },
  BindDerefSet = 7 { line: int, col: int, ctype: str, role: str },
  BindField = 8 { line: int, col: int, ctype: str, field: str, role: str },
  BindFieldSet = 9 { line: int, col: int, ctype: str, field: str, role: str },
  BindFunc = 10 { line: int, col: int, symbol: str, params: arr<str>, ret: str },
  BindValue = 11 { line: int, col: int, symbol: str, ret: str },
  Block = 12 { line: int, col: int, body: arr<Node> },
  Break = 13 { line: int, col: int },
  Call = 14 { line: int, col: int, callee: Node, args: arr<Node>, type_args: arr<NodeType> },
  Cast = 15 { line: int, col: int, value: Node, type: NodeType },
  Compare = 16 { line: int, col: int, op: str, l: Node, r: Node },
  Continue = 17 { line: int, col: int },
  ExprStmt = 18 { line: int, col: int, expr: Node, semi: int },
  Field = 19 { line: int, col: int, recv: Node, name: str },
  Float = 20 { line: int, col: int, val: float },
  For = 21 { line: int, col: int, mode: str, name: str, iter: Node, body: record[k:int, line:int, col:int, body:arr<Node>], types: arr<NodeType>? },
  If = 22 { line: int, col: int, cond: Node, then: record[k:int, line:int, col:int, body:arr<Node>], els: Node? },
  Import = 23 { line: int, col: int, module: str },
  Index = 24 { line: int, col: int, recv: Node, index: Node },
  Int = 25 { line: int, col: int, val: int, big: int },
  Lambda = 26 { line: int, col: int, params: arr<record[mode:str, name:str, line:int, col:int, types:arr<NodeType>?]>, body: record[k:int, line:int, col:int, body:arr<Node>], has_lmb: int, ret_types: arr<NodeType>?, generics: arr<str>, generic_bounds: arr<arr<NodeType>> },
  Let = 27 { line: int, col: int, name: str, value: Node, types: arr<NodeType>? },
  Logical = 28 { line: int, col: int, op: str, l: Node, r: Node },
  Match = 29 { line: int, col: int, subject: Node, arms: arr<record[k:int, pattern:Node, guard:Node?, body:Node]> },
  Null = 30 { line: int, col: int },
  Record = 31 { line: int, col: int, fields: arr<record[name:str, value:Node, line:int, col:int]> },
  Return = 32 { line: int, col: int, value: Node? },
  Str = 33 { line: int, col: int, val: str },
  Sym = 34 { line: int, col: int, name: str },
  Unary = 36 { line: int, col: int, op: str, x: Node },
  Var = 37 { line: int, col: int, name: str, value: Node, types: arr<NodeType>? },
  While = 38 { line: int, col: int, cond: Node, body: record[k:int, line:int, col:int, body:arr<Node>] },
  Wild = 39 { line: int, col: int },
  EnumDecl = 40 { line: int, col: int, name: str, variants: arr<record[name:str, tag:int, fields:arr<record[name:str, type:NodeType]>, line:int, col:int]>, params: arr<str>, param_bounds: arr<arr<NodeType>> },
  TypeAlias = 41 { line: int, col: int, name: str, params: arr<str>, type: NodeType, is_new: int, param_bounds: arr<arr<NodeType>> },
  TraitDecl = 42 { line: int, col: int, name: str, params: arr<str>, methods: arr<record[name:str, type:NodeType, line:int, col:int]> },
  ImplDecl = 43 { line: int, col: int, trait_name: str, target: NodeType, trait_args: arr<NodeType>, target_params: arr<str>, target_bounds: arr<arr<str>>, methods: arr<record[name:str, value:Node, line:int, col:int]> },
}

export K_ARM, K_ARRAY, K_ASSIGN, K_BINARY, K_BIND_ALLOC, K_BIND_DEREF, K_BIND_DEREF_SET, K_BIND_FIELD, K_BIND_FIELD_SET, K_BIND_FUNC, K_BIND_VALUE, K_BLOCK, K_BREAK, K_CALL, K_CAST, K_COMPARE, K_CONTINUE, K_EXPR_STMT, K_FIELD, K_FLOAT, K_FOR, K_IF, K_IMPORT, K_INDEX, K_INT, K_LAMBDA, K_LET, K_LOGICAL, K_MATCH, K_NULL, K_RECORD, K_RETURN, K_STR, K_SYM, K_TYPE, K_UNARY, K_VAR, K_WHILE, K_WILD, K_ENUM_DECL, K_TYPE_ALIAS, K_TRAIT_DECL, K_IMPL_DECL, kind_name;
