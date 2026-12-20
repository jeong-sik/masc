open Board_types

type t = { target : reaction_target; voter : Agent_id.t }

let post ~post_id ~voter = { target = Reaction_post_target post_id; voter }
let comment ~comment_id ~voter = { target = Reaction_comment_target comment_id; voter }
let target vote = vote.target
let voter vote = vote.voter

let to_string vote =
  String.concat ":"
    [ Board_core_json.reaction_target_type_to_string (reaction_target_type_of_target vote.target)
    ; reaction_target_id_to_string vote.target
    ; Agent_id.to_string vote.voter
    ]
;;

let decode raw first second =
  match Board_core_json.reaction_target_type_of_string_exact (String.sub raw 0 first) with
  | None -> None
  | Some kind ->
    let raw_id = String.sub raw (first + 1) (second - first - 1) in
    match reaction_target_of_string kind raw_id with
    | Error _ -> None
    | Ok target when String.equal (reaction_target_id_to_string target) raw_id ->
      let raw_voter = String.sub raw (second + 1) (String.length raw - second - 1) in
      (match Agent_id.of_string raw_voter with
       | Ok voter when String.equal (Agent_id.to_string voter) raw_voter ->
         Some { target; voter }
       | Ok _ | Error _ -> None)
    | Ok _ -> None
;;

let of_string raw =
  match String.index_opt raw ':' with
  | None -> None
  | Some first ->
    match String.index_from_opt raw (first + 1) ':' with
    | None -> None
    | Some second -> decode raw first second
;;
