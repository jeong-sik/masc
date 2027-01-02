open Argument_shape

type target = Number of int | Of_app of string
type part = All | Element of { number : int; from : int } | Region of View.area | Menu of string list

type asked =
  | Windows of string option
  | Look of { at : target; part : part }
  | Run of { window : int option; front : bool; steps : Steps.t list }

type t = { name : string; says : string; takes : asked Argument_shape.t; only_looks : bool }

let windows = {
  name = "mac_windows"; only_looks = true;
  says = "The apps with open windows on this Mac, and the number of each window for mac_look and mac_run. With app, \
          every window of that one.";
  takes = closed (let+ app = may "app" (told "The name or the bundle id of an app." text) in Windows app);
}

let look_name = "mac_look"

let look = {
  name = look_name; only_looks = true;
  says = "See one window. It can lie behind others and does not come to the front. You get a picture, and the elements \
          in view with their numbers, names, values and places. A pixel of that picture is one coordinate, counted from \
          the top left of the window.\n\
          element shows one element alone, with all that is in it and its whole text. region shows a part of the \
          window. Both are as sharp as the screen draws them, and coordinates stay those of the whole window. menu \
          names items of the menu bar: [] its menus, [\"File\"] what is in File.\n\
          For a web page use the browser tools.";
  takes = closed (that (fun ((window, app), (number, from), (region, menu)) ->
      let open Result.Syntax in
      let* at = match window, app with
        | Some window, None -> Ok (Number window)
        | None, Some app -> Ok (Of_app app)
        | Some _, Some _ | None, None -> Error "give window, or app for the window that it has in front" in
      match number, from, region, menu with
      | None, None, None, None -> Ok (Look { at; part = All })
      | Some number, from, None, None ->
        Ok (Look { at; part = Element { number; from = Option.value from ~default:0 } })
      | None, None, Some region, None -> Ok (Look { at; part = Region region })
      | None, None, None, Some path -> Ok (Look { at; part = Menu path })
      | _, _, _, _ -> Error "give at most one of element, region and menu, and from only with element")
      (let+ window = may "window" (told "The number of a window, as mac_windows names it." count)
       and+ app = may "app" (told "Instead of window: the name or bundle id of an app, for the window it has \
                                   in front." text)
       and+ number = may "element" (told "The number of an element." count)
       and+ from = may "from" (told "The byte of its text to go on from." count)
       and+ region = may "region" Steps.region
       and+ menu = may "menu" (many text) in
       (window, app), (number, from), (region, menu)));
}

let run = {
  name = "mac_run"; only_looks = false;
  says = "Do several steps in one app and see what came of them: act, wait and look in one call. The steps go in their \
          order and stop at the first that fails. A screenshot step shows the window at that point. At the end you \
          always get a picture of the window and every element that is new or has changed, so there is no need to look \
          again.\n\
          The app stays behind whatever is in front, and the cursor of the person at this Mac does not move. front \
          does the steps as if by hand instead: the app comes to the front, the real cursor moves, and both go back \
          at the end. It is for hover, and for an app that takes no input in the back.\n\
          Name an element by its number where you can: a step on one that is not what you were told any more stops. \
          fill replaces all that a field holds, and keyboard.type writes where the caret is. menu chooses from the \
          menu bar, or with element from a pop up button or a right click. After a step that opens another window, \
          waitForWindow goes on in that one. If open cannot confirm the file in the window, only waits and screenshots \
          can follow. Check the file and call mac_run with the window number, without another open.\n\
          The apps are real: what a step sends or deletes is sent or deleted.";
  takes = closed (that (fun (window, front, steps) ->
      if Option.is_some window || Option.fold (List.nth_opt steps 0) ~none:false ~some:Steps.opens then
        Ok (Run { window; front = Option.value front ~default:false; steps })
      else Error "without a window the first step has to be open")
      (let+ window = may "window" (told "The number of a window to begin in. Without it the first step is open." count)
       and+ front = may "front" (told "As if by hand, with the app in front." flag)
       and+ steps = need "steps" (many ~least:1 Steps.one) in
       window, front, steps));
}

let all = [ windows; look; run ]
