// Holds presentations against what each Office can read: Microsoft's own schemas, with its rules for values and relations.
using DocumentFormat.OpenXml;
using DocumentFormat.OpenXml.Packaging;
using DocumentFormat.OpenXml.Validation;

var wrong = 0;
foreach (var path in args)
{
    var counts = new List<string>();
    try
    {
        using var file = PresentationDocument.Open(path, false);
        foreach (var version in new[] { FileFormatVersions.Office2010, FileFormatVersions.Office2016, FileFormatVersions.Microsoft365 })
        {
            var found = new OpenXmlValidator(version).Validate(file).ToList();
            wrong += found.Count;
            counts.Add($"{version} {found.Count}");
            foreach (var e in found.DistinctBy(e => (e.Id, e.Description)).Take(8)) Console.WriteLine($"  {version} {e.ErrorType} {e.Id} {e.Part?.Uri} {e.Path?.XPath}: {e.Description}");
        }
        Console.WriteLine($"{path}: {file.PresentationPart?.SlideParts.Count()} slides; problems: {string.Join(", ", counts)}");
    }
    catch (Exception problem) { wrong++; Console.WriteLine($"{path}: {problem.GetType().Name} {problem.Message}"); }
}
return wrong == 0 ? 0 : 1;
