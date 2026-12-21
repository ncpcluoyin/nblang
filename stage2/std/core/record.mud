;; std/core/record.mud — 记录的查询与修改（spec/02 §3 数据表）
;;
;; 语法里的 `p.x` / `p.x = v` 直接降级成 nb_field / nb_set_field（09 §5.13）；
;; 这里把同一组原语暴露成普通函数，供 `record.keys` / `has_field` 这类
;; 无法用语法表达的操作使用。
;;
;; 注意：02 §3 的分组表漏了"记录"这一组模块；按 §3.0"每个原语由且仅由一个
;; std/core 模块导出"，这里补一个 std/core/record。已在 README 的规范偏差里登记。

let field     = c_bind_func("nb_field",     [value, str], value);
let set_field = c_bind_func("nb_set_field", [value, str, value], none);
let has_field = c_bind_func("nb_has_field", [value, str], value);
let keys      = c_bind_func("nb_keys",      [value], value);

export field, set_field, has_field, keys;