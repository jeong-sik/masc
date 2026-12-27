let ink = "#192b43"
let quiet = "#525f74"
let accent = "#2549bb"
let sent_background = "#eaf0ff"

let create () =
  let provider = GObj.css_provider () in
  provider#load_from_data Window_style_source.css;
  provider

let apply provider name widget =
  let context = widget#misc#style_context in
  context#add_class name;
  context#add_provider provider 600
