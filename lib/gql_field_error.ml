type t =
  | Forbidden of string
  | Failed of string

let forbidden msg = Forbidden msg
let failed msg = Failed msg

let message_of_field_error = function
  | Forbidden msg | Failed msg -> msg

let extensions_of_field_error = function
  | Forbidden _ -> Some [ ("code", `String "FORBIDDEN") ]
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
