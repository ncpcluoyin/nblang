"use strict";

/**
 * Zero-dependency VS Code client for the nblang LSP server (`server.js`).
 *
 * Uses VS Code's built-in Node runtime (`ELECTRON_RUN_AS_NODE=1` with `process.execPath`)
 * so users do NOT need `npm install`, `vscode-languageclient`, or an external Node/Python install.
 */

const path = require("path");
const { spawn } = require("child_process");
const vscode = require("vscode");

class LspClient {
  constructor(context, output) {
    this.context = context;
    this.output = output;
    this.proc = null;
    this.buffer = Buffer.alloc(0);
    this.nextId = 1;
    this.pending = new Map();
    this.diagCollection = vscode.languages.createDiagnosticCollection("nblang");
    this.ready = false;
  }

  _getConfig() {
    const cfg = vscode.workspace.getConfiguration("nblang");
    return {
      enabled: cfg.get("lsp.enabled", true),
      compilerPath: cfg.get("compilerPath", ""),
      includeDirs: cfg.get("includeDirs", []),
      diagnosticsOnType: cfg.get("lsp.diagnosticsOnType", true),
      debounceMs: cfg.get("lsp.debounceMs", 350),
    };
  }

  async start() {
    const cfg = this._getConfig();
    if (!cfg.enabled) {
      this.output.appendLine("[nblang-lsp] disabled via setting nblang.lsp.enabled");
      return;
    }
    this.stop();

    const serverScript = path.join(this.context.extensionPath, "server.js");
    const env = Object.assign({}, process.env, { ELECTRON_RUN_AS_NODE: "1" });

    this.proc = spawn(process.execPath, [serverScript, "--stdio"], {
      env,
      stdio: ["pipe", "pipe", "pipe"],
    });

    this.proc.stdout.on("data", (chunk) => this._onData(chunk));
    this.proc.stderr.on("data", (chunk) => {
      this.output.appendLine(`[server stderr] ${chunk.toString("utf8").trim()}`);
    });
    this.proc.on("exit", (code) => {
      this.ready = false;
      this.output.appendLine(`[nblang-lsp] server exited (code=${code})`);
      for (const [, p] of this.pending) p.reject(new Error("LSP server exited"));
      this.pending.clear();
    });

    const workspaceFolders = (vscode.workspace.workspaceFolders || []).map((f) => ({
      uri: f.uri.toString(),
      name: f.name,
    }));

    const initResult = await this.request("initialize", {
      processId: process.pid,
      workspaceFolders,
      capabilities: {},
      initializationOptions: cfg,
    });
    this.notify("initialized", {});
    this.ready = true;
    this.output.appendLine(
      `[nblang-lsp] started (${initResult?.serverInfo?.name || "nblang-lsp"} ${initResult?.serverInfo?.version || ""})`
    );

    // Sync already-open nblang documents
    for (const doc of vscode.workspace.textDocuments) {
      if (doc.languageId === "nblang") this.didOpen(doc);
    }
  }

  stop() {
    this.ready = false;
    if (this.proc) {
      try {
        this.proc.kill();
      } catch (_err) {}
      this.proc = null;
    }
    this.buffer = Buffer.alloc(0);
    for (const [, p] of this.pending) p.reject(new Error("LSP server stopped"));
    this.pending.clear();
  }

  dispose() {
    this.stop();
    this.diagCollection.dispose();
  }

  _send(msg) {
    if (!this.proc || !this.proc.stdin.writable) return;
    const json = JSON.stringify(msg);
    const buf = Buffer.from(json, "utf8");
    this.proc.stdin.write(`Content-Length: ${buf.length}\r\n\r\n`);
    this.proc.stdin.write(buf);
  }

  request(method, params) {
    if (!this.proc) return Promise.resolve(null);
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this._send({ jsonrpc: "2.0", id, method, params });
    });
  }

  notify(method, params) {
    if (!this.proc) return;
    this._send({ jsonrpc: "2.0", method, params });
  }

  _onData(chunk) {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    while (true) {
      const headerEnd = this.buffer.indexOf("\r\n\r\n");
      if (headerEnd === -1) break;
      const headerText = this.buffer.slice(0, headerEnd).toString("ascii");
      const m = /Content-Length:\s*(\d+)/i.exec(headerText);
      if (!m) {
        this.buffer = this.buffer.slice(headerEnd + 4);
        continue;
      }
      const len = parseInt(m[1], 10);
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
      this._handleMessage(msg);
    }
  }

  _handleMessage(msg) {
    if (msg.id !== undefined && this.pending.has(msg.id)) {
      const { resolve, reject } = this.pending.get(msg.id);
      this.pending.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message || "LSP error"));
      else resolve(msg.result);
      return;
    }
    if (msg.method === "textDocument/publishDiagnostics" && msg.params) {
      const uri = vscode.Uri.parse(msg.params.uri);
      const diags = (msg.params.diagnostics || []).map((d) => {
        const range = new vscode.Range(
          d.range.start.line,
          d.range.start.character,
          d.range.end.line,
          d.range.end.character
        );
        const sev =
          d.severity === 2
            ? vscode.DiagnosticSeverity.Warning
            : vscode.DiagnosticSeverity.Error;
        const diag = new vscode.Diagnostic(range, d.message, sev);
        diag.source = d.source || "nblc";
        return diag;
      });
      this.diagCollection.set(uri, diags);
      return;
    }
    if (msg.method === "window/logMessage" && msg.params) {
      this.output.appendLine(msg.params.message);
    }
  }

  didOpen(doc) {
    this.notify("textDocument/didOpen", {
      textDocument: {
        uri: doc.uri.toString(),
        languageId: doc.languageId,
        version: doc.version,
        text: doc.getText(),
      },
    });
  }

  didChange(doc) {
    this.notify("textDocument/didChange", {
      textDocument: { uri: doc.uri.toString(), version: doc.version },
      contentChanges: [{ text: doc.getText() }],
    });
  }

  didSave(doc) {
    this.notify("textDocument/didSave", {
      textDocument: { uri: doc.uri.toString() },
      text: doc.getText(),
    });
  }

  didClose(doc) {
    this.notify("textDocument/didClose", {
      textDocument: { uri: doc.uri.toString() },
    });
  }

  pushConfig() {
    this.notify("workspace/didChangeConfiguration", {
      settings: { nblang: this._getConfig() },
    });
  }
}

function mapSymbolKind(lspKind) {
  const m = {
    2: vscode.SymbolKind.Module,
    10: vscode.SymbolKind.Enum,
    11: vscode.SymbolKind.Interface,
    12: vscode.SymbolKind.Function,
    13: vscode.SymbolKind.Variable,
    14: vscode.SymbolKind.Constant,
    23: vscode.SymbolKind.Struct,
  };
  return m[lspKind] !== undefined ? m[lspKind] : vscode.SymbolKind.Variable;
}

function mapCompletionKind(lspKind) {
  const m = {
    3: vscode.CompletionItemKind.Function,
    6: vscode.CompletionItemKind.Variable,
    8: vscode.CompletionItemKind.Interface,
    9: vscode.CompletionItemKind.Module,
    13: vscode.CompletionItemKind.Enum,
    14: vscode.CompletionItemKind.Keyword,
    15: vscode.CompletionItemKind.Snippet,
    21: vscode.CompletionItemKind.Constant,
    22: vscode.CompletionItemKind.Struct,
    25: vscode.CompletionItemKind.TypeParameter,
  };
  return m[lspKind] !== undefined ? m[lspKind] : vscode.CompletionItemKind.Text;
}

function activate(context) {
  const output = vscode.window.createOutputChannel("nblang LSP");
  const client = new LspClient(context, output);
  const statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
  statusBar.text = "$(code) nblang";
  statusBar.tooltip = "nblang LSP (click to restart)";
  statusBar.command = "nblang.restartServer";
  statusBar.show();

  context.subscriptions.push(output, client, statusBar);

  client.start().catch((err) => {
    output.appendLine(`[nblang-lsp] start failed: ${err.message}`);
  });

  const selector = { language: "nblang", scheme: "file" };

  context.subscriptions.push(
    vscode.workspace.onDidOpenTextDocument((doc) => {
      if (doc.languageId === "nblang" && client.ready) client.didOpen(doc);
    }),
    vscode.workspace.onDidChangeTextDocument((e) => {
      if (e.document.languageId === "nblang" && client.ready) client.didChange(e.document);
    }),
    vscode.workspace.onDidSaveTextDocument((doc) => {
      if (doc.languageId === "nblang" && client.ready) client.didSave(doc);
    }),
    vscode.workspace.onDidCloseTextDocument((doc) => {
      if (doc.languageId === "nblang" && client.ready) client.didClose(doc);
    }),
    vscode.workspace.onDidChangeConfiguration((e) => {
      if (e.affectsConfiguration("nblang") && client.ready) client.pushConfig();
    })
  );

  // Document Symbols (Outline)
  context.subscriptions.push(
    vscode.languages.registerDocumentSymbolProvider(selector, {
      async provideDocumentSymbols(doc) {
        if (!client.ready) return [];
        const list = await client.request("textDocument/documentSymbol", {
          textDocument: { uri: doc.uri.toString() },
        });
        return (list || []).map((s) => {
          const range = new vscode.Range(
            s.range.start.line, s.range.start.character,
            s.range.end.line, s.range.end.character
          );
          const sel = new vscode.Range(
            s.selectionRange.start.line, s.selectionRange.start.character,
            s.selectionRange.end.line, s.selectionRange.end.character
          );
          return new vscode.DocumentSymbol(s.name, s.detail || "", mapSymbolKind(s.kind), range, sel);
        });
      },
    })
  );

  // Completion (`.` member completion + keywords/types/locals/snippets)
  context.subscriptions.push(
    vscode.languages.registerCompletionItemProvider(selector, {
      async provideCompletionItems(doc, pos) {
        if (!client.ready) return [];
        const res = await client.request("textDocument/completion", {
          textDocument: { uri: doc.uri.toString() },
          position: { line: pos.line, character: pos.character },
        });
        const items = (res && res.items) || [];
        return items.map((it) => {
          const ci = new vscode.CompletionItem(it.label, mapCompletionKind(it.kind));
          if (it.detail) ci.detail = it.detail;
          if (it.documentation) {
            ci.documentation = new vscode.MarkdownString(
              typeof it.documentation === "string" ? it.documentation : it.documentation.value
            );
          }
          if (it.insertText) {
            ci.insertText =
              it.insertTextFormat === 2
                ? new vscode.SnippetString(it.insertText)
                : it.insertText;
          }
          return ci;
        });
      },
    }, ".")
  );

  // Hover
  context.subscriptions.push(
    vscode.languages.registerHoverProvider(selector, {
      async provideHover(doc, pos) {
        if (!client.ready) return null;
        const res = await client.request("textDocument/hover", {
          textDocument: { uri: doc.uri.toString() },
          position: { line: pos.line, character: pos.character },
        });
        if (!res || !res.contents) return null;
        const val = typeof res.contents === "string" ? res.contents : res.contents.value;
        return new vscode.Hover(new vscode.MarkdownString(val));
      },
    })
  );

  // Go to Definition
  context.subscriptions.push(
    vscode.languages.registerDefinitionProvider(selector, {
      async provideDefinition(doc, pos) {
        if (!client.ready) return null;
        const res = await client.request("textDocument/definition", {
          textDocument: { uri: doc.uri.toString() },
          position: { line: pos.line, character: pos.character },
        });
        if (!res || !res.uri) return null;
        return new vscode.Location(
          vscode.Uri.parse(res.uri),
          new vscode.Range(
            res.range.start.line, res.range.start.character,
            res.range.end.line, res.range.end.character
          )
        );
      },
    })
  );

  // Workspace Symbol Search
  context.subscriptions.push(
    vscode.languages.registerWorkspaceSymbolProvider({
      async provideWorkspaceSymbols(query) {
        if (!client.ready) return [];
        const list = await client.request("workspace/symbol", { query });
        return (list || []).map((s) =>
          new vscode.SymbolInformation(
            s.name,
            mapSymbolKind(s.kind),
            "",
            new vscode.Location(
              vscode.Uri.parse(s.location.uri),
              new vscode.Range(
                s.location.range.start.line, s.location.range.start.character,
                s.location.range.end.line, s.location.range.end.character
              )
            )
          )
        );
      },
    })
  );

  // Commands
  context.subscriptions.push(
    vscode.commands.registerCommand("nblang.restartServer", async () => {
      await client.start();
      vscode.window.showInformationMessage("nblang LSP restarted.");
    }),
    vscode.commands.registerCommand("nblang.checkFile", () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor || editor.document.languageId !== "nblang") {
        vscode.window.showInformationMessage("Open an nblang (.mud) file to check.");
        return;
      }
      if (client.ready) client.didSave(editor.document);
    })
  );
}

function deactivate() {}

module.exports = { activate, deactivate };
