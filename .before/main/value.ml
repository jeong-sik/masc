open Mac_apps.Mac_port

let text = function
  | Text it -> Some it
  | Nothing | Unread | Number _ | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> None

let number = function
  | Number it -> Some it
  | Nothing | Unread | Text _ | Flag _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> None

let flag = function
  | Flag it -> Some it
  | Nothing | Unread | Text _ | Number _ | Element _ | Many _ | Place _ | Extent _ | Span _ -> None

let span = function
  | Span (from, length) -> Some (from, length)
  | Nothing | Unread | Text _ | Number _ | Flag _ | Element _ | Many _ | Place _ | Extent _ -> None

let element = function
  | Element it -> Some it
  | Nothing | Unread | Text _ | Number _ | Flag _ | Many _ | Place _ | Extent _ | Span _ -> None

let elements = function
  | Many them -> List.filter_map element (Array.to_list them)
  | Nothing | Unread | Text _ | Number _ | Flag _ | Element _ | Place _ | Extent _ | Span _ -> []

let corner = function
  | Place it -> Some it
  | Nothing | Unread | Text _ | Number _ | Flag _ | Element _ | Many _ | Extent _ | Span _ -> None

let size = function
  | Extent it -> Some it
  | Nothing | Unread | Text _ | Number _ | Flag _ | Element _ | Many _ | Place _ | Span _ -> None

let frame ~place ~extent = match corner place, size extent with
  | Some { x; y }, Some { width; height } -> Some { left = x; top = y; wide = width; high = height }
  | (Some _ | None), _ -> None

let only kind = function
  | Ok [ value ] -> kind value
  | Ok _ | Error _ -> None
