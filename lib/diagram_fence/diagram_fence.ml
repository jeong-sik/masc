let is_diagram tag =
  List.mem (String.lowercase_ascii (String.trim tag)) Diagram_fence_names.names
