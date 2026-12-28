#!/usr/bin/env node
"use strict";

/**
 * nblang Language Server (zero-dependency pure Node.js, JSON-RPC 2.0 over stdio).
 *
 * Works both inside the nblang VS Code extension and standalone from any LSP client
 * (Neovim, Helix, Zed, Emacs eglot, ...):
 *
 *   node editors/vscode/server.js --stdio
 *
 * Features:
 *   - Diagnostics (runs `nblc -c` on open, save, and debounced edits)
 *   - Document Symbols (let / var / enum / export, with function/trait/record kinds)
 *   - Completion (imported module members after `.`, keywords, builtins, locals, snippets)
 *   - Hover (doc comments + declaration signatures for locals, imports, builtins)
 *   - Go to Definition (local symbols, params, and cross-file imported `mod.sym`)
 *   - Workspace Symbol search (across open documents)
 */

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawn } = require("child_process");

// ---------------------------------------------------------------------------
// URI helpers (Windows & POSIX safe)
// ---------------------------------------------------------------------------

function uriToPath(uri) {
  if (!uri || !uri.startsWith("file://")) return null;
  let rest = decodeURIComponent(uri.slice("file://".length));
  // Windows: file:///C:/foo/bar -> /C:/foo/bar -> C:\foo\bar
  if (process.platform === "win32") {
    if (/^\/[A-Za-z]:/.test(rest)) rest = rest.slice(1);
    return path.normalize(rest.replace(/\//g, "\\"));
  }
  return path.normalize(rest);
}

function pathToUri(fsPath) {
  let abs = path.resolve(fsPath).replace(/\\/g, "/");
  if (process.platform === "win32") {
    if (!abs.startsWith("/")) abs = "/" + abs;
    return "file://" + encodeURI(abs).replace(/#/g, "%23").replace(/\?/g, "%3F");
  }
  return "file://" + encodeURI(abs).replace(/#/g, "%23").replace(/\?/g, "%3F");
}

function normalizeFsKey(p) {
  if (!p) return "";
  const r = path.resolve(p);
  return process.platform === "win32" ? r.toLowerCase() : r;
}

// ---------------------------------------------------------------------------
// LSP framing (Content-Length JSON-RPC 2.0)
// ---------------------------------------------------------------------------

class RpcTransport {
  constructor(input, output, onMessage) {
    this.input = input;
    this.output = output;
    this.onMessage = onMessage;
    this.buffer = Buffer.alloc(0);
    input.on("data", (chunk) => this._onData(chunk));
    input.on("end", () => process.exit(0));
  }

  _onData(chunk) {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    while (true) {
      const headerEnd = this.buffer.indexOf("\r\n\r\n");
      if (headerEnd === -1) break;
      const headerText = this.buffer.slice(0, headerEnd).toString("ascii");
      const match = /Content-Length:\s*(\d+)/i.exec(headerText);
      if (!match) {
        this.buffer = this.buffer.slice(headerEnd + 4);
        continue;
      }
      const len = parseInt(match[1], 10);
      const total = headerEnd + 4 + len;
      if (this.buffer.length < total) break;
      const body = this.buffer.slice(headerEnd + 4, total).toString("utf8");
      this.buffer = this.buffer.slice(total);
      let msg;
      try {
        msg = JSON.parse(body);
      } catch (_err) {
        continue;
      }
      this.onMessage(msg);
    }
  }

  send(msg) {
    const json = JSON.stringify(msg);
    const buf = Buffer.from(json, "utf8");
    const header = `Content-Length: ${buf.length}\r\n\r\n`;
    this.output.write(header);
    this.output.write(buf);
  }
}

// ---------------------------------------------------------------------------
// Language metadata (keywords, builtins, docs)
// ---------------------------------------------------------------------------

const KEYWORDS = [
  { label: "let", doc: "Bind an immutable value, function, type (`let point<type> = record[...];`), type set, trait (`let show<trait> = trait[...];`), or impl (`let show<point><impl> = impl[...];`)." },
  { label: "var", doc: "Bind a mutable local or module variable." },
  { label: "lmb", doc: "Lambda expression: `lmb (x<int>)<int> { x + 1 }` (`let` optional, `var` for mutable params)." },
  { label: "record", doc: "Record value or type: `record[ x: 1, y: 2 ]` / `record[ x: int, y: int ]`." },
  { label: "type", doc: "Declaration meta-annotation (not a reserved keyword): `let point<type> = record[...];`, `let user_id<type> = int;`, `let box<T><type> = record[val: T];`. Only valid on top-level `let`." },
  { label: "trait", doc: "Trait declaration (optional `<trait>` meta-annotation, supports generics): `let Show = trait[ show: fn(Self)<str> ];` / `let show<trait> = trait[ ... ];` / `let Sink<Item> = trait[ push: fn(Self, Item)<Self> ];`." },
  { label: "impl", doc: "Trait implementation (optional `<impl>` meta-annotation, static dispatch; supports generic targets, 3-tier specificity, bounded method monomorphization, and cohesive `record[ Trait: impl[...] ]`): `let Show<Point> = impl[ ... ];` / `let show<point><impl> = impl[ ... ];`." },
  { label: "enum", doc: "Tagged enum declaration: `enum Opt { Some(x: int), None }`." },
  { label: "flow", doc: "Workflow literal (no import needed): `flow<Ctx>[ f, g ]` (pure) or `flow<Ctx, E>[ step1, \"name\": step2 if cond, on: hk, ...sub ]`." },
  { label: "match", doc: "Pattern matching expression." },
  { label: "if", doc: "Conditional expression / statement." },
  { label: "else", doc: "Else branch of an `if`." },
  { label: "while", doc: "While loop." },
  { label: "for", doc: "For loop (`let` optional): `for x in xs`, `for i, x in xs`, `for i in 0..10:2`, `for i in 0..10:-3` (half-open `[a, b)`)." },
  { label: "in", doc: "Membership / iterator keyword." },
  { label: "defer", doc: "Run cleanup expression when the enclosing scope exits." },
  { label: "return", doc: "Return from the enclosing function." },
  { label: "break", doc: "Break out of the enclosing loop." },
  { label: "continue", doc: "Skip to the next iteration of the enclosing loop." },
  { label: "import", doc: "Import modules: `import \"std/core/io\";`, `import wf: \"std/core/flow\";`, `import [ \"std/core/vec\", res: \"std/core/result\" ];`." },
  { label: "export", doc: "Export module symbols: `export main, foo;`." },
  { label: "and", doc: "Logical AND (short-circuiting)." },
  { label: "or", doc: "Logical OR (short-circuiting)." },
  { label: "not", doc: "Logical NOT." },
  { label: "is", doc: "Reference identity comparison (use `is null` / `is not null` for records)." },
  { label: "null", doc: "The null value." },
];

const BUILTIN_TYPES = [
  { label: "int", doc: "64-bit signed integer." },
  { label: "float", doc: "64-bit IEEE-754 floating-point number." },
  { label: "str", doc: "Immutable UTF-8 byte string." },
  { label: "handle", doc: "Opaque C FFI handle." },
  { label: "arr", doc: "Fixed-length array type: `arr<T>`." },
  { label: "vec", doc: "Growable vector type: `vec<T>`." },
  { label: "map", doc: "Hash map type: `map<K, V>`." },
  { label: "set", doc: "Hash set type: `set<T>`." },
  { label: "Option", doc: "Optional value type: `Option<T>`." },
  { label: "Result", doc: "Success/error value type: `Result<T, E>`." },
  { label: "fn", doc: "Function type: `fn(A, B)<R>`." },
  { label: "Self", doc: "Implementing type placeholder inside `trait[...]`." },
  { label: "Sink", doc: "Sink trait for `<|` operator: `let Sink<Item> = trait[ push: fn(Self, Item)<Self> ];`." },
  { label: "Stream", doc: "IO stream (`io.stdout`, `io.stderr`, `io.stdin`, `io.stream(fd)`) implementing `Sink<str>` and `Source<str>` with `write`, `read`, `read_line` methods." },
  { label: "Flow", doc: "Fallible workflow record `record[names, steps, hooks, __call: fn(Ctx)<Result<Ctx, E>>]`." },
  { label: "PureFlow", doc: "Pure workflow record `record[names, steps, hooks, __call: fn(Ctx)<Ctx>]`." },
];

const SNIPPETS = [
  {
    label: "lmb",
    detail: "Function / lambda",
    insertText: "lmb (${1:x<int>})<${2:int}> {\n  $0\n};",
    doc: "Lambda function template",
  },
  {
    label: "flow",
    detail: "Workflow literal",
    insertText: "flow<${1:Ctx}, ${2:str}>[\n  $0\n]",
    doc: "Declarative workflow literal (`std/core/flow`)",
  },
  {
    label: "trait",
    detail: "Trait declaration",
    insertText: "let ${1:Name} = trait[\n  ${2:method}: fn(Self)<${3:str}>\n];",
    doc: "Unified `let` trait declaration",
  },
  {
    label: "impl",
    detail: "Trait implementation",
    insertText: "let ${1:Trait}<${2:Type}> = impl[\n  ${3:method}: lmb (self<${2:Type}>)<${4:str}> {\n    ${0}\n  },\n];",
    doc: "Unified `let` trait implementation (static dispatch)",
  },
  {
    label: "enum",
    detail: "Enum declaration",
    insertText: "enum ${1:Name} {\n  ${2:Variant}(${3:value: int}),\n  ${4:Empty}\n};",
    doc: "Tagged enum declaration",
  },
  {
    label: "record",
    detail: "Record literal",
    insertText: "record[ ${1:field}: ${2:value} ]",
    doc: "Record literal",
  },
  {
    label: "for-range",
    detail: "Range for loop",
    insertText: "for ${1:i} in ${2:0}..${3:10} {\n  $0\n};",
    doc: "Half-open integer range loop (supports optional `:step`, negative step counts down from `end - 1`)",
  },
  {
    label: "for-idx",
    detail: "Indexed for loop",
    insertText: "for ${1:i}, ${2:x} in ${3:xs} {\n  $0\n};",
    doc: "Loop with zero-based index over iterables or ranges",
  },
  {
    label: "import",
    detail: "Import module",
    insertText: "import \"${1:std/core/io}\";",
    doc: "Import a module (alias = last path segment)",
  },
];

// LSP SymbolKind values
const SK_FUNCTION = 12;
const SK_VARIABLE = 13;
const SK_CONSTANT = 14;
const SK_ENUM = 10;
const SK_INTERFACE = 11;
const SK_STRUCT = 23;
const SK_MODULE = 2;

// LSP CompletionItemKind values
const CK_KEYWORD = 14;
const CK_TYPE = 25;
const CK_FUNCTION = 3;
const CK_VARIABLE = 6;
const CK_CONSTANT = 21;
const CK_INTERFACE = 8;
const CK_STRUCT = 22;
const CK_ENUM = 13;
const CK_MODULE = 9;
const CK_SNIPPET = 15;

// ---------------------------------------------------------------------------
// Lightweight nblang source analyzer (symbols, imports, exports, docs)
// ---------------------------------------------------------------------------

function extractDocComment(lines, lineIdx) {
  const doc = [];
  for (let i = lineIdx - 1; i >= 0; i--) {
    const trimmed = lines[i].trim();
    if (trimmed.startsWith(";;")) {
      doc.unshift(trimmed.replace(/^;+\s?/, ""));
    } else if (trimmed === "") {
      break;
    } else {
      break;
    }
  }
  return doc.join("\n").trim();
}

function classifyDecl(rhs) {
  const s = rhs.trim();
  if (/^lmb\b/.test(s)) return { kind: SK_FUNCTION, ck: CK_FUNCTION, tag: "fn" };
  if (/^trait\b/.test(s)) return { kind: SK_INTERFACE, ck: CK_INTERFACE, tag: "trait" };
  if (/^impl\b/.test(s)) return { kind: SK_CLASS, ck: CK_STRUCT, tag: "impl" };
  if (/^record\b/.test(s)) return { kind: SK_STRUCT, ck: CK_STRUCT, tag: "record" };
  if (/^flow\s*</.test(s)) return { kind: SK_VARIABLE, ck: CK_VARIABLE, tag: "flow" };
  if (/^import\s*\(/.test(s)) return { kind: SK_MODULE, ck: CK_MODULE, tag: "module" };
  if (/^<[^>]+>\s*;?$/.test(s)) return { kind: SK_INTERFACE, ck: CK_INTERFACE, tag: "typeset" };
  return { kind: SK_CONSTANT, ck: CK_CONSTANT, tag: "let" };
}

function importBasename(spec) {
  const parts = spec.split(/[\\/]/);
  return parts[parts.length - 1] || spec;
}

function parseDocument(text) {
  const lines = text.split(/\r?\n/);
  const symbols = [];
  const imports = new Map(); // alias -> moduleSpec
  const exports = new Set();
  let inImportList = false;

  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const line = raw.replace(/;;.*$/, ""); // strip line comments for parsing

    // Multi-line or single-line `import [ ... ];`
    if (inImportList || /^\s*import\s*\[/.test(line)) {
      const startPart = inImportList ? line : line.replace(/^\s*import\s*\[/, "");
      const closeIdx = startPart.indexOf("]");
      const body = closeIdx >= 0 ? startPart.slice(0, closeIdx) : startPart;
      inImportList = closeIdx < 0;
      const itemRe = /(?:([A-Za-z_][A-Za-z0-9_]*)\s*:\s*)?"([^"]+)"/g;
      let im;
      while ((im = itemRe.exec(body)) !== null) {
        const alias = im[1] || importBasename(im[2]);
        const spec = im[2];
        imports.set(alias, spec);
        const col = Math.max(0, raw.indexOf(im[0]));
        symbols.push({
          name: alias,
          line: i,
          col,
          endCol: col + (im[1] ? im[1].length : im[0].length),
          kind: SK_MODULE,
          ck: CK_MODULE,
          tag: "module",
          detail: `import "${spec}"`,
          doc: extractDocComment(lines, i),
          signature: im[0].trim(),
          topLevel: true,
        });
      }
      if (closeIdx >= 0 || inImportList) continue;
    }

    // `import alias: "path";` or `import "path";`
    const sugarImp = /^\s*import\s+(?:([A-Za-z_][A-Za-z0-9_]*)\s*:\s*)?"([^"]+)"/.exec(line);
    if (sugarImp) {
      const spec = sugarImp[2];
      const alias = sugarImp[1] || importBasename(spec);
      imports.set(alias, spec);
      const col = Math.max(0, raw.indexOf(alias) >= 0 ? raw.indexOf(alias) : raw.indexOf(spec));
      symbols.push({
        name: alias,
        line: i,
        col,
        endCol: col + alias.length,
        kind: SK_MODULE,
        ck: CK_MODULE,
        tag: "module",
        detail: `import "${spec}"`,
        doc: extractDocComment(lines, i),
        signature: raw.trim(),
        topLevel: true,
      });
      continue;
    }

    // export a, b, c;
    const expMatch = /^\s*export\s+([^;]+)/.exec(line);
    if (expMatch) {
      for (const part of expMatch[1].split(",")) {
        const name = part.trim();
        if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) exports.add(name);
      }
    }

    // let mod = import("path");
    const impMatch = /^\s*let\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*import\s*\(\s*"([^"]+)"\s*\)/.exec(line);
    if (impMatch) {
      const alias = impMatch[1];
      const spec = impMatch[2];
      imports.set(alias, spec);
      const col = raw.indexOf(alias);
      symbols.push({
        name: alias,
        line: i,
        col: col >= 0 ? col : 0,
        endCol: (col >= 0 ? col : 0) + alias.length,
        kind: SK_MODULE,
        ck: CK_MODULE,
        tag: "module",
        detail: `import("${spec}")`,
        doc: extractDocComment(lines, i),
        signature: raw.trim(),
        topLevel: !/^\s{2,}/.test(raw),
      });
      continue;
    }

    // let Name<T> = ...  OR  let name<type> = ...  OR  let name = ...
    const letMatch = /^(\s*)(let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<([^>]*)>)?\s*=\s*(.*)$/.exec(line);
    if (letMatch) {
      const indent = letMatch[1];
      const kw = letMatch[2];
      const name = letMatch[3];
      const typeAnn = letMatch[4] ? `<${letMatch[4]}>` : "";
      const rhs = letMatch[5] || "";
      const cls = kw === "var"
        ? { kind: SK_VARIABLE, ck: CK_VARIABLE, tag: "var" }
        : classifyDecl(rhs);
      const col = raw.indexOf(name);
      // Extract compact signature up to opening `{` if it's a lambda
      let sig = raw.trim();
      const braceIdx = sig.indexOf("{");
      if (cls.tag === "fn" && braceIdx > 0) sig = sig.slice(0, braceIdx).trim();
      if (sig.length > 160) sig = sig.slice(0, 157) + "...";

      symbols.push({
        name,
        line: i,
        col: col >= 0 ? col : 0,
        endCol: (col >= 0 ? col : 0) + name.length,
        kind: cls.kind,
        ck: cls.ck,
        tag: cls.tag,
        detail: typeAnn ? `${cls.tag} ${typeAnn}` : cls.tag,
        doc: extractDocComment(lines, i),
        signature: sig,
        topLevel: indent.length === 0,
      });
      continue;
    }

    // enum Name { ... }
    const enumMatch = /^(\s*)enum\s+([A-Za-z_][A-Za-z0-9_]*)/.exec(line);
    if (enumMatch) {
      const name = enumMatch[2];
      const col = raw.indexOf(name);
      symbols.push({
        name,
        line: i,
        col: col >= 0 ? col : 0,
        endCol: (col >= 0 ? col : 0) + name.length,
        kind: SK_ENUM,
        ck: CK_ENUM,
        tag: "enum",
        detail: "enum",
        doc: extractDocComment(lines, i),
        signature: raw.trim(),
        topLevel: enumMatch[1].length === 0,
      });
      continue;
    }
  }

  return { lines, symbols, imports, exports };
}

function wordAt(line, character) {
  if (typeof line !== "string") return null;
  let start = character;
  while (start > 0 && /[A-Za-z0-9_]/.test(line[start - 1])) start--;
  let end = character;
  while (end < line.length && /[A-Za-z0-9_]/.test(line[end])) end++;
  if (start === end) return null;
  const word = line.slice(start, end);
  // Check if preceded by `mod.`
  let qualifier = null;
  if (start > 0 && line[start - 1] === ".") {
    let qStart = start - 1;
    while (qStart > 0 && /[A-Za-z0-9_]/.test(line[qStart - 1])) qStart--;
    if (qStart < start - 1) qualifier = line.slice(qStart, start - 1);
  }
  return { word, qualifier, start, end };
}

// ---------------------------------------------------------------------------
// Server state
// ---------------------------------------------------------------------------

class NblangLspServer {
  constructor(transport) {
    this.transport = transport;
    this.documents = new Map(); // uri -> { text, version, parsed }
    this.workspaceFolders = [];
    this.config = {
      compilerPath: "",
      includeDirs: [],
      diagnosticsOnType: true,
      debounceMs: 350,
    };
    this.timers = new Map(); // uri -> Timeout
    this.activeProcs = new Map(); // uri -> ChildProcess
    this.fileCache = new Map(); // absPath -> { mtimeMs, parsed }
  }

  log(msg) {
    this.transport.send({
      jsonrpc: "2.0",
      method: "window/logMessage",
      params: { type: 3, message: `[nblang-lsp] ${msg}` },
    });
  }

  findCompiler(docPath) {
    const candidates = [];
    if (this.config.compilerPath) {
      candidates.push(this.config.compilerPath);
    }
    const roots = this._searchRoots(docPath);
    for (const root of roots) {
      candidates.push(
        path.join(root, "stage2", "bin", "nblc1.exe"),
        path.join(root, "stage2", "bin", "nblc1"),
        path.join(root, "stage1b", "bin", "nblc.exe"),
        path.join(root, "stage1b", "bin", "nblc")
      );
    }
    for (const c of candidates) {
      if (c && fs.existsSync(c)) return c;
    }
    return process.platform === "win32" ? "nblc.exe" : "nblc";
  }

  _searchRoots(docPath) {
    const roots = [];
    for (const wf of this.workspaceFolders) {
      if (wf && !roots.includes(wf)) roots.push(wf);
    }
    if (docPath) {
      let dir = path.dirname(docPath);
      for (let i = 0; i < 8; i++) {
        if (fs.existsSync(path.join(dir, "stage2")) || fs.existsSync(path.join(dir, "stage1b"))) {
          if (!roots.includes(dir)) roots.push(dir);
          break;
        }
        const parent = path.dirname(dir);
        if (parent === dir) break;
        dir = parent;
      }
    }
    return roots;
  }

  resolveIncludeDirs(docPath) {
    const dirs = [];
    const add = (d) => {
      if (!d) return;
      const n = path.resolve(d);
      if (fs.existsSync(n) && !dirs.includes(n)) dirs.push(n);
    };
    if (docPath) add(path.dirname(docPath));
    for (const d of this.config.includeDirs || []) {
      if (path.isAbsolute(d)) {
        add(d);
      } else {
        for (const r of this._searchRoots(docPath)) add(path.join(r, d));
      }
    }
    for (const r of this._searchRoots(docPath)) {
      add(path.join(r, "stage2"));
      add(path.join(r, "stage1b"));
      add(r);
    }
    return dirs;
  }

  resolveModuleFile(spec, docPath) {
    const rel = spec.endsWith(".mud") ? spec : `${spec}.mud`;
    const dirs = this.resolveIncludeDirs(docPath);
    for (const d of dirs) {
      const candidate = path.join(d, rel);
      if (fs.existsSync(candidate)) return candidate;
    }
    return null;
  }

  getParsedFile(absPath) {
    const uri = pathToUri(absPath);
    if (this.documents.has(uri)) return this.documents.get(uri).parsed;
    try {
      const stat = fs.statSync(absPath);
      const cached = this.fileCache.get(absPath);
      if (cached && cached.mtimeMs === stat.mtimeMs) return cached.parsed;
      const text = fs.readFileSync(absPath, "utf8");
      const parsed = parseDocument(text);
      this.fileCache.set(absPath, { mtimeMs: stat.mtimeMs, parsed });
      return parsed;
    } catch (_err) {
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // Diagnostics via `nblc -c`
  // -------------------------------------------------------------------------

  scheduleDiagnostics(uri, immediate = false) {
    if (this.timers.has(uri)) {
      clearTimeout(this.timers.get(uri));
      this.timers.delete(uri);
    }
    if (immediate) {
      this.runDiagnostics(uri);
    } else if (this.config.diagnosticsOnType) {
      const ms = Math.max(100, Number(this.config.debounceMs) || 350);
      this.timers.set(uri, setTimeout(() => {
        this.timers.delete(uri);
        this.runDiagnostics(uri);
      }, ms));
    }
  }

  runDiagnostics(uri) {
    const doc = this.documents.get(uri);
    if (!doc) return;
    const docPath = uriToPath(uri);
    if (!docPath) return;

    // Cancel any in-flight check for this URI
    if (this.activeProcs.has(uri)) {
      try { this.activeProcs.get(uri).kill(); } catch (_err) {}
      this.activeProcs.delete(uri);
    }

    const compiler = this.findCompiler(docPath);
    const incDirs = this.resolveIncludeDirs(docPath);
    const modName = path.basename(docPath, ".mud");

    // Check against a temp file if the buffer has unsaved changes
    let targetPath = docPath;
    let tempFile = null;
    try {
      const diskText = fs.existsSync(docPath) ? fs.readFileSync(docPath, "utf8") : null;
      if (diskText !== doc.text) {
        const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "nblang-lsp-"));
        tempFile = path.join(tmpDir, path.basename(docPath));
        fs.writeFileSync(tempFile, doc.text, "utf8");
        targetPath = tempFile;
      }
    } catch (_err) {
      targetPath = docPath;
    }

    const args = ["-c"];
    for (const d of incDirs) args.push("-I", d);
    args.push(targetPath);

    let stderr = "";
    let stdout = "";
    let child;
    try {
      child = spawn(compiler, args, {
        cwd: path.dirname(docPath),
        stdio: ["ignore", "pipe", "pipe"],
      });
    } catch (err) {
      this._cleanupTemp(tempFile);
      this.transport.send({
        jsonrpc: "2.0",
        method: "textDocument/publishDiagnostics",
        params: { uri, diagnostics: [] },
      });
      this.log(`failed to spawn compiler '${compiler}': ${err.message}`);
      return;
    }

    this.activeProcs.set(uri, child);
    child.stdout.on("data", (d) => { stdout += d.toString("utf8"); });
    child.stderr.on("data", (d) => { stderr += d.toString("utf8"); });
    child.on("error", (err) => {
      this._cleanupTemp(tempFile);
      if (this.activeProcs.get(uri) === child) this.activeProcs.delete(uri);
      this.log(`compiler error '${compiler}': ${err.message}`);
    });
    child.on("close", () => {
      this._cleanupTemp(tempFile);
      if (this.activeProcs.get(uri) !== child) return; // superseded
      this.activeProcs.delete(uri);
      const output = `${stderr}\n${stdout}`;
      const diagnostics = this._parseDiagnostics(output, doc, modName, docPath);
      this.transport.send({
        jsonrpc: "2.0",
        method: "textDocument/publishDiagnostics",
        params: { uri, diagnostics },
      });
    });
  }

  _cleanupTemp(tempFile) {
    if (!tempFile) return;
    try {
      fs.unlinkSync(tempFile);
      fs.rmdirSync(path.dirname(tempFile));
    } catch (_err) {}
  }

  _parseDiagnostics(output, doc, modName, docPath) {
    const diagnostics = [];
    const seen = new Set();
    const lines = output.split(/\r?\n/);
    const lineCount = doc.parsed.lines.length;

    for (const raw of lines) {
      const text = raw.trim();
      if (!text) continue;
      if (/^nblc:\s+\d+\s+(error|warning)s?$/.test(text)) continue;

      let sev = 1; // Error
      let file = null;
      let line = 1;
      let col = 1;
      let msg = text;

      // Pattern 1: `nblc: error: mod:line:col: message`
      let m = /^nblc:\s*(error|warning):\s*(.+?):(\d+):(\d+):\s*(.+)$/.exec(text);
      if (m) {
        sev = m[1] === "warning" ? 2 : 1;
        file = m[2];
        line = parseInt(m[3], 10);
        col = parseInt(m[4], 10);
        msg = m[5];
      } else {
        // Pattern 2: `mod:line:col: error: message`
        m = /^(.+?):(\d+):(\d+):\s*(error|warning):\s*(.+)$/.exec(text);
        if (m) {
          file = m[1];
          line = parseInt(m[2], 10);
          col = parseInt(m[3], 10);
          sev = m[4] === "warning" ? 2 : 1;
          msg = m[5];
        } else {
          continue;
        }
      }

      // Filter to this file (if diagnostic names another module, keep at line 0 with prefix)
      const baseNoExt = file ? path.basename(file, ".mud") : modName;
      const isThisFile =
        !file ||
        baseNoExt === modName ||
        normalizeFsKey(file) === normalizeFsKey(docPath);

      let l0 = Math.max(0, Math.min(lineCount - 1, line - 1));
      let c0 = Math.max(0, col - 1);
      if (!isThisFile) {
        l0 = 0;
        c0 = 0;
        msg = `[${file}:${line}:${col}] ${msg}`;
      }

      const key = `${l0}:${c0}:${sev}:${msg}`;
      if (seen.has(key)) continue;
      seen.add(key);

      const srcLine = doc.parsed.lines[l0] || "";
      let endCol = Math.min(srcLine.length, c0 + 1);
      // Expand underline to full identifier if sitting on one
      if (c0 < srcLine.length && /[A-Za-z0-9_]/.test(srcLine[c0])) {
        let e = c0;
        while (e < srcLine.length && /[A-Za-z0-9_]/.test(srcLine[e])) e++;
        endCol = e;
      }

      diagnostics.push({
        range: {
          start: { line: l0, character: c0 },
          end: { line: l0, character: Math.max(c0 + 1, endCol) },
        },
        severity: sev,
        source: "nblc",
        message: msg,
      });
    }
    return diagnostics;
  }

  // -------------------------------------------------------------------------
  // LSP Request Handlers
  // -------------------------------------------------------------------------

  handle(msg) {
    const { id, method, params } = msg;

    if (method === "initialize") {
      this.workspaceFolders = [];
      if (params && Array.isArray(params.workspaceFolders)) {
        for (const wf of params.workspaceFolders) {
          const p = uriToPath(wf.uri);
          if (p) this.workspaceFolders.push(p);
        }
      } else if (params && params.rootUri) {
        const p = uriToPath(params.rootUri);
        if (p) this.workspaceFolders.push(p);
      } else if (params && params.rootPath) {
        this.workspaceFolders.push(params.rootPath);
      }
      if (params && params.initializationOptions) {
        Object.assign(this.config, params.initializationOptions);
      }
      this.transport.send({
        jsonrpc: "2.0",
        id,
        result: {
          capabilities: {
            textDocumentSync: 1, // Full
            documentSymbolProvider: true,
            workspaceSymbolProvider: true,
            hoverProvider: true,
            definitionProvider: true,
            completionProvider: {
              triggerCharacters: ["."],
              resolveProvider: false,
            },
          },
          serverInfo: { name: "nblang-lsp", version: "0.3.0" },
        },
      });
      return;
    }

    if (method === "initialized") return;

    if (method === "shutdown") {
      this.transport.send({ jsonrpc: "2.0", id, result: null });
      return;
    }

    if (method === "exit") {
      process.exit(0);
    }

    if (method === "workspace/didChangeConfiguration") {
      const settings = (params && params.settings && params.settings.nblang) || {};
      if (typeof settings.compilerPath === "string") this.config.compilerPath = settings.compilerPath;
      if (Array.isArray(settings.includeDirs)) this.config.includeDirs = settings.includeDirs;
      if (settings.lsp) {
        if (typeof settings.lsp.diagnosticsOnType === "boolean") {
          this.config.diagnosticsOnType = settings.lsp.diagnosticsOnType;
        }
        if (typeof settings.lsp.debounceMs === "number") {
          this.config.debounceMs = settings.lsp.debounceMs;
        }
      }
      return;
    }

    if (method === "textDocument/didOpen") {
      const td = params.textDocument;
      this.documents.set(td.uri, {
        text: td.text,
        version: td.version,
        parsed: parseDocument(td.text),
      });
      this.scheduleDiagnostics(td.uri, true);
      return;
    }

    if (method === "textDocument/didChange") {
      const td = params.textDocument;
      const changes = params.contentChanges || [];
      if (changes.length > 0 && typeof changes[changes.length - 1].text === "string") {
        const text = changes[changes.length - 1].text;
        this.documents.set(td.uri, {
          text,
          version: td.version,
          parsed: parseDocument(text),
        });
        this.scheduleDiagnostics(td.uri, false);
      }
      return;
    }

    if (method === "textDocument/didSave") {
      const uri = params.textDocument.uri;
      if (typeof params.text === "string") {
        this.documents.set(uri, {
          text: params.text,
          version: (this.documents.get(uri)?.version || 0) + 1,
          parsed: parseDocument(params.text),
        });
      }
      this.scheduleDiagnostics(uri, true);
      return;
    }

    if (method === "textDocument/didClose") {
      const uri = params.textDocument.uri;
      this.documents.delete(uri);
      if (this.timers.has(uri)) {
        clearTimeout(this.timers.get(uri));
        this.timers.delete(uri);
      }
      this.transport.send({
        jsonrpc: "2.0",
        method: "textDocument/publishDiagnostics",
        params: { uri, diagnostics: [] },
      });
      return;
    }

    if (method === "textDocument/documentSymbol") {
      const doc = this.documents.get(params.textDocument.uri);
      if (!doc) return this._reply(id, []);
      const result = doc.parsed.symbols.map((s) => ({
        name: s.name,
        detail: s.detail,
        kind: s.kind,
        range: {
          start: { line: s.line, character: 0 },
          end: { line: s.line, character: (doc.parsed.lines[s.line] || "").length },
        },
        selectionRange: {
          start: { line: s.line, character: s.col },
          end: { line: s.line, character: s.endCol },
        },
      }));
      return this._reply(id, result);
    }

    if (method === "workspace/symbol") {
      const q = ((params && params.query) || "").toLowerCase();
      const result = [];
      for (const [uri, doc] of this.documents.entries()) {
        for (const s of doc.parsed.symbols) {
          if (!s.topLevel) continue;
          if (q && !s.name.toLowerCase().includes(q)) continue;
          result.push({
            name: s.name,
            kind: s.kind,
            location: {
              uri,
              range: {
                start: { line: s.line, character: s.col },
                end: { line: s.line, character: s.endCol },
              },
            },
          });
        }
      }
      return this._reply(id, result);
    }

    if (method === "textDocument/completion") {
      return this._reply(id, this._complete(params));
    }

    if (method === "textDocument/hover") {
      return this._reply(id, this._hover(params));
    }

    if (method === "textDocument/definition") {
      return this._reply(id, this._definition(params));
    }

    if (id !== undefined && id !== null) {
      this._reply(id, null);
    }
  }

  _reply(id, result) {
    this.transport.send({ jsonrpc: "2.0", id, result });
  }

  _complete(params) {
    const uri = params.textDocument.uri;
    const pos = params.position;
    const doc = this.documents.get(uri);
    if (!doc) return { isIncomplete: false, items: [] };
    const docPath = uriToPath(uri);
    const line = doc.parsed.lines[pos.line] || "";
    const before = line.slice(0, pos.character);

    // Member completion: `alias.`
    const dotMatch = /([A-Za-z_][A-Za-z0-9_]*)\.[A-Za-z0-9_]*$/.exec(before);
    if (dotMatch) {
      const alias = dotMatch[1];
      const spec = doc.parsed.imports.get(alias);
      if (spec) {
        const modFile = this.resolveModuleFile(spec, docPath);
        if (modFile) {
          const modParsed = this.getParsedFile(modFile);
          if (modParsed) {
            const items = [];
            for (const s of modParsed.symbols) {
              if (!s.topLevel) continue;
              if (modParsed.exports.size > 0 && !modParsed.exports.has(s.name)) continue;
              items.push({
                label: s.name,
                kind: s.ck,
                detail: `${alias}.${s.name} — ${s.detail}`,
                documentation: s.doc
                  ? { kind: "markdown", value: `\`\`\`nblang\n${s.signature}\n\`\`\`\n\n${s.doc}` }
                  : { kind: "markdown", value: `\`\`\`nblang\n${s.signature}\n\`\`\`` },
              });
            }
            return { isIncomplete: false, items };
          }
        }
      }
      return { isIncomplete: false, items: [] };
    }

    // General completion: local symbols + keywords + builtins + snippets
    const items = [];
    const seen = new Set();
    for (const s of doc.parsed.symbols) {
      if (seen.has(s.name)) continue;
      seen.add(s.name);
      items.push({
        label: s.name,
        kind: s.ck,
        detail: s.detail,
        documentation: s.doc ? { kind: "markdown", value: s.doc } : undefined,
      });
    }
    for (const kw of KEYWORDS) {
      if (seen.has(kw.label)) continue;
      items.push({
        label: kw.label,
        kind: CK_KEYWORD,
        detail: "keyword",
        documentation: { kind: "markdown", value: kw.doc },
      });
    }
    for (const ty of BUILTIN_TYPES) {
      if (seen.has(ty.label)) continue;
      items.push({
        label: ty.label,
        kind: CK_TYPE,
        detail: "builtin type",
        documentation: { kind: "markdown", value: ty.doc },
      });
    }
    for (const sn of SNIPPETS) {
      items.push({
        label: sn.label,
        kind: CK_SNIPPET,
        detail: sn.detail,
        insertText: sn.insertText,
        insertTextFormat: 2, // Snippet
        documentation: { kind: "markdown", value: sn.doc },
      });
    }
    return { isIncomplete: false, items };
  }

  _hover(params) {
    const uri = params.textDocument.uri;
    const pos = params.position;
    const doc = this.documents.get(uri);
    if (!doc) return null;
    const docPath = uriToPath(uri);
    const line = doc.parsed.lines[pos.line] || "";
    const tok = wordAt(line, pos.character);
    if (!tok) return null;

    // Qualified: `mod.sym`
    if (tok.qualifier) {
      const spec = doc.parsed.imports.get(tok.qualifier);
      if (spec) {
        const modFile = this.resolveModuleFile(spec, docPath);
        if (modFile) {
          const modParsed = this.getParsedFile(modFile);
          if (modParsed) {
            const sym = modParsed.symbols.find((s) => s.name === tok.word && s.topLevel);
            if (sym) {
              const md = [`\`\`\`nblang\n${sym.signature}\n\`\`\``, `*from \`${spec}\`*`];
              if (sym.doc) md.push(sym.doc);
              return { contents: { kind: "markdown", value: md.join("\n\n") } };
            }
          }
        }
      }
    }

    // Local symbol
    const local = doc.parsed.symbols.find((s) => s.name === tok.word);
    if (local) {
      const md = [`\`\`\`nblang\n${local.signature}\n\`\`\``];
      if (local.doc) md.push(local.doc);
      return { contents: { kind: "markdown", value: md.join("\n\n") } };
    }

    // Keyword / builtin type
    const kw = KEYWORDS.find((k) => k.label === tok.word);
    if (kw) return { contents: { kind: "markdown", value: `**keyword** \`${kw.label}\`\n\n${kw.doc}` } };
    const ty = BUILTIN_TYPES.find((t) => t.label === tok.word);
    if (ty) return { contents: { kind: "markdown", value: `**type** \`${ty.label}\`\n\n${ty.doc}` } };

    return null;
  }

  _definition(params) {
    const uri = params.textDocument.uri;
    const pos = params.position;
    const doc = this.documents.get(uri);
    if (!doc) return null;
    const docPath = uriToPath(uri);
    const line = doc.parsed.lines[pos.line] || "";
    const tok = wordAt(line, pos.character);
    if (!tok) return null;

    // Qualified: `mod.sym` -> jump into module file
    if (tok.qualifier) {
      const spec = doc.parsed.imports.get(tok.qualifier);
      if (spec) {
        const modFile = this.resolveModuleFile(spec, docPath);
        if (modFile) {
          const modParsed = this.getParsedFile(modFile);
          if (modParsed) {
            const sym = modParsed.symbols.find((s) => s.name === tok.word && s.topLevel);
            if (sym) {
              return {
                uri: pathToUri(modFile),
                range: {
                  start: { line: sym.line, character: sym.col },
                  end: { line: sym.line, character: sym.endCol },
                },
              };
            }
          }
          return {
            uri: pathToUri(modFile),
            range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
          };
        }
      }
    }

    // If hovering on a module alias itself -> jump to its file
    if (doc.parsed.imports.has(tok.word)) {
      const modFile = this.resolveModuleFile(doc.parsed.imports.get(tok.word), docPath);
      if (modFile) {
        return {
          uri: pathToUri(modFile),
          range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
        };
      }
    }

    // Local symbol (prefer closest preceding declaration, else first match)
    let best = null;
    for (const s of doc.parsed.symbols) {
      if (s.name !== tok.word) continue;
      if (!best || (s.line <= pos.line && s.line >= best.line)) best = s;
    }
    if (best) {
      return {
        uri,
        range: {
          start: { line: best.line, character: best.col },
          end: { line: best.line, character: best.endCol },
        },
      };
    }

    return null;
  }
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

function main() {
  let server;
  const transport = new RpcTransport(process.stdin, process.stdout, (msg) => {
    try {
      server.handle(msg);
    } catch (err) {
      if (msg && msg.id !== undefined && msg.id !== null) {
        transport.send({
          jsonrpc: "2.0",
          id: msg.id,
          error: { code: -32603, message: String(err && err.message ? err.message : err) },
        });
      }
    }
  });
  server = new NblangLspServer(transport);
}

main();
