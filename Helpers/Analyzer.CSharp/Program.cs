using System.Text.Json;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;

if (args.Length == 0)
{
    Console.WriteLine(JsonSerializer.Serialize(new { error = "Missing file path" }));
    return;
}

var filePath = args[0];
if (!File.Exists(filePath))
{
    Console.WriteLine(JsonSerializer.Serialize(new { error = "File not found" }));
    return;
}

var text = await File.ReadAllTextAsync(filePath);
var tree = CSharpSyntaxTree.ParseText(text);
var root = (CompilationUnitSyntax)tree.GetRoot();

var classes = new List<object>();

foreach (var classDecl in root.DescendantNodes().OfType<ClassDeclarationSyntax>())
{
    var methods = new List<object>();
    foreach (var method in classDecl.DescendantNodes().OfType<MethodDeclarationSyntax>())
    {
        if (method.Body == null && method.ExpressionBody == null) continue;

        var isLifecycle = method.Identifier.Text == "OnAppearing" ||
                          method.Identifier.Text == "OnDisappearing" ||
                          method.Identifier.Text == "OnBindingContextChanged";

        var parameters = method.ParameterList.Parameters.Select(p => new
        {
            name = p.Identifier.Text,
            type = p.Type?.ToString() ?? "object"
        }).ToList();

        methods.Add(new
        {
            name = method.Identifier.Text,
            parameters,
            isAsync = method.Modifiers.Any(m => m.Text == "async"),
            isLifecycle
        });
    }

    bool isMauiPage = classDecl.BaseList?.Types.Any(t =>
        t.Type.ToString().Contains("ContentPage") ||
        t.Type.ToString().Contains("Page")
    ) == true;

    classes.Add(new
    {
        name = classDecl.Identifier.Text,
        methods,
        isMauiPage
    });
}

Console.WriteLine(JsonSerializer.Serialize(new { language = "csharp", items = classes },
    new JsonSerializerOptions { WriteIndented = false }));
