(* A published artifact as the shared routes show it. See shared_artifact.mli. *)

type t =
  { id : string
  ; revision : int
  ; title : string
  ; summary : string
  ; format : Published_artifact.format
  ; author : string
  ; created_at : string
  ; sha256 : string
  ; bytes : int
  }

let selected config ~id = Share_config.mem_artifact config id

let of_latest config ~id (latest : Published_artifact.revision) =
  if not (selected config ~id)
  then None
  else
    Some
      { id
      ; revision = latest.revision
      ; title = latest.title
      ; summary = latest.summary
      ; format = latest.format
      ; author = latest.author
      ; created_at = latest.created_at
      ; sha256 = latest.body.sha256
      ; bytes = latest.body.bytes
      }
;;

let id t = t.id
let revision t = t.revision
let created_at t = t.created_at

let to_yojson t : Yojson.Safe.t =
  `Assoc
    [ "id", `String t.id
    ; "url", `String (Published_artifact.url t.id)
    ; "revision", `Int t.revision
    ; "title", `String t.title
    ; "summary", `String t.summary
    ; "format", `String (Published_artifact.format_name t.format)
    ; "author", `String t.author
    ; "created_at", `String t.created_at
    ; ( "body"
      , `Assoc
          [ ( "_blob"
            , `Assoc
                [ "sha256", `String t.sha256
                ; "bytes", `Int t.bytes
                ; "mime", `String (Published_artifact.media_type t.format)
                ] )
          ] )
    ; "task_id", `Null
    ; "goal_id", `Null
    ]
;;
