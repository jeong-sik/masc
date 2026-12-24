module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Current = Keeper_memory_os_current
module Memory = Keeper_memory_os_types
module By_post = Map.Make (String)

type memory =
  { keeper : string
  ; fact : Memory.fact
  }

type group =
  { post : Board.post
  ; memories : memory list
  }

type t =
  { groups : group list
  ; unreadable_keepers : string list
  }

let post_of_basis = function
  | Memory.Observed (Memory.Board { post_id; comment_id = _ }) ->
    Some (Board_types.Post_id.to_string post_id)
  | Memory.Observed (Memory.Transcript | Memory.Personal _) | Memory.Derived _ -> None

let add_memory ~keeper by_post (fact : Memory.fact) =
  match post_of_basis fact.basis with
  | None -> by_post
  | Some post_id ->
    By_post.update post_id
      (fun earlier -> Some ({ keeper; fact } :: Option.value earlier ~default:[]))
      by_post

let from_several_keepers = function
  | [] -> false
  | first :: rest ->
    List.exists (fun memory -> not (String.equal memory.keeper first.keeper)) rest

(* The reason can name server paths, so it goes to the server log and the
   caller gets the Keeper's name. *)
let collect ~keepers_dir keepers =
  List.fold_left
    (fun (by_post, unreadable) keeper ->
       match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper with
       | Error reason ->
         Log.Misc.warn "graphql boardPostMemories: Keeper %s: %s" keeper reason;
         by_post, keeper :: unreadable
       | Ok None -> by_post, unreadable
       | Ok (Some snapshot) ->
         List.fold_left (add_memory ~keeper) by_post snapshot.facts, unreadable)
    (By_post.empty, []) keepers

let group_of ~reader post_id memories =
  match Board_dispatch.read_post_for_evidence ~reader ~post_id with
  | Ok post -> Ok (Some { post; memories = List.rev memories })
  | Error
      ( Board.Read_post_not_found _ | Board.Read_comment_not_found _
      | Board.Read_invalid_id _ ) ->
    Ok None
  | Error (Board.Read_source_unavailable _ as error) ->
    Error (Board_tool_format.board_error_to_string (Board.board_error_of_read_error error))

let newest_post_first a b = Float.compare b.post.Board.created_at a.post.Board.created_at

let read ~base_path ~reads_keeper ~reader =
  let open Result.Syntax in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path).keepers_dir in
  let* keepers =
    Current.list_keeper_ids_with_suffix ~keepers_dir ~suffix:Current.suffix
    |> Result.map_error (fun reason ->
      Log.Misc.warn "graphql boardPostMemories: %s" reason;
      "Keeper memories cannot be listed")
  in
  let by_post, unreadable = collect ~keepers_dir (List.filter reads_keeper keepers) in
  let* groups =
    By_post.fold
      (fun post_id memories groups ->
         let* groups = groups in
         if from_several_keepers memories
         then
           let* group = group_of ~reader post_id memories in
           Ok (Option.fold group ~none:groups ~some:(fun group -> group :: groups))
         else Ok groups)
      by_post (Ok [])
  in
  Ok
    { groups = List.sort newest_post_first groups
    ; unreadable_keepers = List.rev unreadable
    }

let make_field ~read =
  let memory_typ =
    Schema.obj "BoardPostMemory"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ m -> m.keeper)
        ; Schema.field "memoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ m -> Memory.memory_id m.fact)
        ; Schema.field "claim"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ m -> m.fact.claim)
        ; Schema.field "firstSeen"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ m -> m.fact.first_seen)
        ]
  in
  let group_typ =
    Schema.obj "BoardPostMemoryGroup"
      ~fields:
        [ Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ g -> Board_types.Post_id.to_string g.post.id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ g -> g.post.title)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ g -> g.post.created_at)
        ; Schema.field "memories"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null memory_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ g -> g.memories)
        ]
  in
  let memories_typ =
    Schema.obj "BoardPostMemories"
      ~fields:
        [ Schema.field "groups"
            ~doc:"Posts that memories of two or more Keepers name, newest post first."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null group_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ t -> t.groups)
        ; Schema.field "unreadableKeepers"
            ~doc:"Keepers the caller may read whose memory could not be read."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ t -> t.unreadable_keepers)
        ]
  in
  Schema.io_field "boardPostMemories"
    ~doc:
      "Current memories of different Keepers that name the same Board post as \
       where they were read. The post id is the one each memory recorded. \
       Nothing is inferred from the text and nothing is stored."
    ~typ:(Schema.non_null memories_typ)
    ~args:Arg.[]
    ~resolve:(fun info () -> read info.Schema.ctx)
