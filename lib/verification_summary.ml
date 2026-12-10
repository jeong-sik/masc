type t =
  { total : int
  ; unreadable : Verification.unreadable_request list
  }

let listing : unit Verification.listing =
  Verification.listing ~project:Verification.check_shown ()
;;

let read ~base_path =
  Result.map
    (fun (scan : unit Verification.scan) ->
      { total = List.length scan.Verification.readable
      ; unreadable = scan.Verification.unreadable
      })
    (Verification.list_projected listing base_path)
;;
