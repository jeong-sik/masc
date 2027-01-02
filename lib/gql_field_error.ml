type t =
  | Forbidden of string
  | Keeper_roster_unavailable of string
  | Unavailable of string
  | Failed of string

let forbidden msg = Forbidden msg
let unavailable msg = Unavailable msg
let failed msg = Failed msg

let message_of_field_error = function
  | Forbidden msg | Keeper_roster_unavailable msg | Unavailable msg | Failed msg -> msg

let extensions_of_field_error = function
  | Forbidden _ -> Some [ ("code", `String "FORBIDDEN") ]
  | Keeper_roster_unavailable _ -> Some [ ("code", `String "KEEPER_ROSTER_UNAVAILABLE") ]
  | Unavailable _ -> Some [ ("code", `String "UNAVAILABLE") ]
  | Failed _ -> None

module Schema =
  Graphql_schema.Make
    (struct
      type +'a t = 'a

      let bind t f = f t
      let return t = t

      module Stream = struct
        type 'a t = 'a Seq.t

        let map t f = Seq.map f t
        let iter t f = Seq.iter f t
        let close _t = ()
      end
    end)
    (struct
      type nonrec t = t

      let message_of_field_error = message_of_field_error
      let extensions_of_field_error = extensions_of_field_error
    end)
