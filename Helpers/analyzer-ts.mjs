// analyzer-ts.mjs
import { Project } from "ts-morph";
import * as fs from "fs";

const filePath = process.argv[2];
if (!fs.existsSync(filePath)) {
  console.log(JSON.stringify({ error: "File not found" }));
  process.exit(0);
}

const project = new Project({});
const sourceFile = project.addSourceFileAtPath(filePath);

const functions = [];
const components = [];

// Exported functions
sourceFile.getFunctions().forEach(fn => {
  if (fn.isExported()) {
    const params = fn.getParameters().map(p => ({
      name: p.getName(),
      type: p.getTypeNode()?.getText() || "any"
    }));
    functions.push({ name: fn.getName(), params, kind: "function" });
  }
});

// React components: function + starts with uppercase OR uses JSX
sourceFile.getDescendantsOfKind("FunctionDeclaration").forEach(node => {
  if (!node.isExported()) return;
  const name = node.getName();
  if (!name || !/^[A-Z]/.test(name)) return;

  // Heuristic: if body contains JSX or returns JSX → component
  const body = node.getBody()?.getText() || "";
  if (body.includes("<") && body.includes(">")) {
    const propsParam = node.getParameters()[0];
    const propsType = propsParam?.getTypeNode()?.getText() || "any";
    components.push({ name, propsType, kind: "react_component" });
  }
});

// Custom hooks: starts with "use"
sourceFile.getFunctions().forEach(fn => {
  const name = fn.getName();
  if (name && /^use[A-Z]/.test(name) && fn.isExported()) {
    const params = fn.getParameters().map(p => ({
      name: p.getName(),
      type: p.getTypeNode()?.getText() || "any"
    }));
    functions.push({ name, params, kind: "custom_hook" });
  }
});

console.log(JSON.stringify({ language: "typescript", items: [...functions, ...components] }));