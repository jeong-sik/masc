type t =
  | Unheard_in_the_back
  | Unanswered
  | Unheard_by_its_page
  | Caret_unsaid
  | Insertion_unsaid
  | Value_unsaid
  | Value_hidden
  | Hidden_empty
  | Holds of string
  | Open_before
  | File_unsaid
  | At_rest
  | Moves of { after : float; where : View.area }
  | Old_picture

let words = function
  | Unheard_in_the_back ->
    "the window does not get the keyboard in the back, and its app may have let this go by: front does that"
  | Unanswered -> "the app has not answered yet, as when a menu or a dialog opens"
  | Unheard_by_its_page ->
    "the page may not have heard of it, as when its button to send stays off: click the field, press Meta+a and type \
     instead"
  | Caret_unsaid -> "the app does not say where the caret is"
  | Insertion_unsaid -> "the app accepted the input but did not confirm the insertion. Check before typing again"
  | Value_unsaid -> "the resulting value could not be read. Check the field before repeating the input"
  | Value_hidden -> "the field hides its value. The text could not be verified"
  | Hidden_empty -> "the hidden field still reports an empty value. Check it before continuing"
  | Holds now -> "it now holds " ^ Words.name now
  | Open_before -> "a window of this name was open before, and the app does not say which file is in it"
  | File_unsaid -> "the app does not say whether the file is in it"
  | At_rest -> Pages.at_rest ^ ": waitForText goes by its elements"
  | Moves { after = _; where = { View.x; y; width; height } } ->
    Printf.sprintf "it still moves, in the %dx%d from %d,%d" width height x y
  | Old_picture -> Pages.at_rest ^ ". Where the picture does not agree with the elements, it is an old one"
