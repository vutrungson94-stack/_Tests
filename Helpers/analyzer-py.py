# analyzer-py.py
import ast
import sys
import json

if len(sys.argv) < 2:
    print(json.dumps({"error": "Missing file path"}))
    sys.exit(0)

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as f:
        tree = ast.parse(f.read())
except Exception as e:
    print(json.dumps({"error": str(e)}))
    sys.exit(0)

items = []

class Visitor(ast.NodeVisitor):
    def visit_FunctionDef(self, node):
        if not getattr(node, 'decorator_list', None):  # skip @property, @staticmethod unless needed
            params = [{"name": arg.arg, "type": "any"} for arg in node.args.args if arg.arg != 'self']
            items.append({
                "name": node.name,
                "params": params,
                "kind": "function",
                "is_method": 'self' in [arg.arg for arg in node.args.args]
            })
        self.generic_visit(node)

    def visit_ClassDef(self, node):
        # Optional: collect class methods later
        self.generic_visit(node)

Visitor().visit(tree)
print(json.dumps({"language": "python", "items": items}))