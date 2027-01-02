open Mac_apps.Mac_port

(* Lists of a window that scrolls name ever new elements. *)
let most_kept = 10_000

module Make (Mac : S) = struct
  module Numbers = Hashtbl.Make (struct
      type t = Mac.element
      let equal = Mac.same
      let hash = Mac.hash
    end)

  type known = {
    pid : int;
    element : Mac.element;
    told : Tree.told option;
    seen : Tree.told option;
    at : point option;
    by_keys : bool;
  }

  type t = {
    numbers : int Numbers.t;
    known : (int, known) Hashtbl.t;
    mutable last : int;
    sizes : (int, int * int) Hashtbl.t;
    lists : (int, int list) Hashtbl.t;
    places : (int, (View.area * Tree.told) list) Hashtbl.t;
    lock : Mutex.t;
  }

  let create () =
    { numbers = Numbers.create 256; known = Hashtbl.create 256; last = 0; sizes = Hashtbl.create 8;
      lists = Hashtbl.create 8; places = Hashtbl.create 8; lock = Mutex.create () }

  let locked desk what = Mutex.protect desk.lock what

  let forget desk number =
    Option.iter (fun { element; _ } -> Numbers.remove desk.numbers element) (Hashtbl.find_opt desk.known number);
    Hashtbl.remove desk.known number

  let number desk ~pid element =
    locked desk (fun () -> match Numbers.find_opt desk.numbers element with
        | Some number -> number
        | None ->
          desk.last <- desk.last + 1;
          forget desk (desk.last - most_kept);
          Numbers.replace desk.numbers element desk.last;
          Hashtbl.replace desk.known desk.last
            { pid; element; told = None; seen = None; at = None; by_keys = false };
          desk.last)

  let change desk number change =
    locked desk (fun () ->
        Option.iter (fun known -> Hashtbl.replace desk.known number (change known)) (Hashtbl.find_opt desk.known number))

  let tell desk number told = change desk number (fun known -> { known with told = Some told; seen = Some told })
  let see desk number now = change desk number (fun known -> { known with seen = Some now })
  let tell_place desk number at = change desk number (fun known -> { known with at })
  let tell_keys desk ~pid element =
    change desk (number desk ~pid element) (fun known -> { known with by_keys = true })

  let known desk number = locked desk (fun () -> Hashtbl.find_opt desk.known number)

  let told desk number = match known desk number with
    | Some { element; told = Some told; pid = _; seen = _; at = _; by_keys = _ } -> Some (element, told)
    | Some _ | None -> None

  let place desk number = Option.bind (known desk number) (fun known -> known.at)

  let find desk ~pid number = match known desk number with
    | Some known when known.pid = pid -> told desk number
    | Some _ | None -> None

  let gets_keys desk element =
    let number = locked desk (fun () -> Numbers.find_opt desk.numbers element) in
    Option.fold (Option.bind number (known desk)) ~none:false ~some:(fun known -> known.by_keys)

  let is_news desk number now = Option.bind (known desk number) (fun known -> known.seen) <> Some now

  let tell_size desk ~window size = locked desk (fun () -> Hashtbl.replace desk.sizes window size)
  let size desk ~window = locked desk (fun () -> Hashtbl.find_opt desk.sizes window)
  let tell_list desk ~window numbers = locked desk (fun () -> Hashtbl.replace desk.lists window numbers)
  let list desk ~window =
    locked desk (fun () -> Option.value (Hashtbl.find_opt desk.lists window) ~default:[])

  let tell_places desk ~window places = locked desk (fun () -> Hashtbl.replace desk.places window places)
  let there desk ~window at =
    let places = locked desk (fun () -> Option.value (Hashtbl.find_opt desk.places window) ~default:[]) in
    List.fold_left (fun found (area, told) -> if View.contains area at then Some told else found) None places

  let keep desk windows =
    locked desk (fun () ->
        let has_a_window pid = List.exists (fun (window : window) -> window.pid = pid) windows in
        let gone = Hashtbl.fold (fun number { pid; _ } gone ->
            if has_a_window pid then gone else number :: gone) desk.known [] in
        List.iter (forget desk) gone;
        let is_open number = List.exists (fun (window : window) -> window.number = number) windows in
        let of_open table =
          Hashtbl.filter_map_inplace (fun number it -> if is_open number then Some it else None) table in
        of_open desk.sizes;
        of_open desk.lists;
        of_open desk.places)
end
