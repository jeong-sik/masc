module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Review = World_memory_review

(* graphql 0.14 looks up enum values by physical equality. [Some reason]
   allocated by the resolver does not match the one in the schema. *)
type outcome = Saved | Stale | Conflict | Unavailable | Uncertain

let outcome_of_result = function
  | Ok _ -> Saved
  | Error Review.Stale -> Stale
  | Error Review.Conflict -> Conflict
  | Error Review.Unavailable -> Unavailable
  | Error Review.Uncertain -> Uncertain
;;

type 'ctx fields =
  { reader : 'ctx -> Review.reader option
  ; mark : ('ctx, Review.mark option) Schema.typ
  ; save : ('ctx, unit) Schema.field
  }

let make ~reader ~start_mutation =
  let choices =
    [ Schema.enum_value "UNREVIEWED" ~value:Review.Unreviewed
    ; Schema.enum_value "LATER" ~value:Review.Later
    ; Schema.enum_value "CHECKED" ~value:Review.Checked ]
  in
  let decision = Schema.enum "WorldMemoryReviewDecision" ~values:choices in
  let choice = Arg.enum "WorldMemoryReviewDecision" ~values:choices in
  let scope = Arg.enum "WorldMemoryReviewScope"
      ~values:[ Schema.enum_value "CURRENT" ~value:Review.Current
              ; Schema.enum_value "HISTORY" ~value:Review.History ]
  in
  let field name typ (read : Review.mark -> _) =
    Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ row -> read row)
  in
  let mark = Schema.obj "WorldMemoryReview" ~fields:
    [ field "seq" (Schema.non_null Schema.int) (fun row -> row.seq)
    ; field "version" (Schema.non_null Schema.string) (fun row -> row.version)
    ; field "decision" (Schema.non_null decision) (fun row -> row.decision)
    ; field "generation" (Schema.non_null Schema.int) (fun row -> row.generation)
    ; field "changeId" Schema.string (fun row -> row.change_id) ]
  in
  let outcome = Schema.enum "WorldMemoryReviewOutcome" ~values:
    [ Schema.enum_value "SAVED" ~value:Saved
    ; Schema.enum_value "STALE" ~value:Stale
    ; Schema.enum_value "CONFLICT" ~value:Conflict
    ; Schema.enum_value "UNAVAILABLE" ~value:Unavailable
    ; Schema.enum_value "UNCERTAIN" ~value:Uncertain ]
  in
  let result = Schema.obj "WorldMemoryReviewResult" ~fields:
    [ Schema.field "outcome" ~typ:(Schema.non_null outcome) ~args:Arg.[]
        ~resolve:(fun _ response -> outcome_of_result response)
    ; Schema.field "review" ~typ:mark ~args:Arg.[]
        ~resolve:(fun _ response -> Result.to_option response) ]
  in
  let field = "saveWorldMemoryReview" in
  let save =
    Schema.io_field field ~typ:(Schema.non_null result)
      ~args:Arg.[ arg "scope" ~typ:(non_null scope)
                ; arg "seq" ~typ:(non_null int)
                ; arg "version" ~typ:(non_null string)
                ; arg "decision" ~typ:(non_null choice)
                ; arg "expectedChangeId" ~typ:string ]
      ~resolve:(fun info () scope seq version decision expected_change_id ->
        let open Result.Syntax in
        let+ reader, reads_keeper = start_mutation info.Schema.ctx ~field in
        Domain_pool_ref.submit_io_or_inline ~name:"Graphql_world_memory_review.save" (fun () ->
          Review.set reader ~reads_keeper { scope; seq; version; decision; expected_change_id }))
  in
  { reader; mark; save }
;;

let marks fields read =
  Schema.io_field "myReviews" ~typ:(Schema.list (Schema.non_null fields.mark)) ~args:Arg.[]
    ~resolve:(fun info snapshot ->
      Ok (Option.bind (fields.reader info.Schema.ctx) (fun reader ->
        Domain_pool_ref.submit_io_or_inline ~name:"Graphql_world_memory_review.read" (fun () ->
          Result.to_option (read reader snapshot)))))
;;

let current_field fields project = marks fields (fun reader snapshot -> Review.current reader (project snapshot))
let history_field fields = marks fields Review.history
let save_field fields = fields.save
