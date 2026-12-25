# Filters of jq that jaq does not define.

def IN(s): any(s == .; .);
def IN(source; s): any(source == s; .);
def INDEX(stream; f): reduce stream as $row ({}; .[$row | f | tostring] = $row);
def INDEX(f): INDEX(.[]; f);

def row(quote; $name):
  def cell:
    if . == null then ""
    elif isstring then quote
    elif isarray or isobject then
      error("\($name) takes numbers, strings, booleans and null; make \(type) values text first, with tojson or join")
    else tojson
    end;
  if isarray then [.[] | cell]
  else error("\($name) takes an array, not \(type): [.a, .b] | \($name)")
  end;
def @csv: row("\"" + (split("\"") | join("\"\"")) + "\""; "@csv") | join(",");
def @tsv:
  row(
    split("\\") | join("\\\\") | split("\t") | join("\\t") | split("\n") | join("\\n") | split("\r") | join("\\r");
    "@tsv"
  ) | join("\t");
