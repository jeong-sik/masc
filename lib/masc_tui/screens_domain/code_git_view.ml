open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

type line = {
  tone : Theme.status_token option;
  text : string;
}

let draw_lines ({ grid; theme; body; _ } as pane : Code_pane.t) lines =
  Code_pane.scrolled pane lines ~draw:(fun ~y { tone; text } ->
      let style =
        match tone with
        | Some tone -> H.status_style ~theme tone
        | None -> H.text_style ~theme ()
      in
      ignore
        (H.put_clipped ~grid ~clip:body ~x:body.x ~y ~max_w:body.w ~style text
          : int))

let draw pane reading ~answer ~headline ~lines =
  match answer with
  | Some answer ->
      Code_pane.headline pane (headline answer);
      draw_lines pane (lines answer)
  | None -> Code_pane.unanswered pane reading

(* {1 Of the tree} *)

let change_line (change : Wire_infra.git_status_change) =
  let flag set mark = if set then mark else '.' in
  {
    tone =
      Some
        (if change.conflicted then Theme.Status_critical
         else if change.staged then Theme.Status_ok
         else Theme.Status_attention);
    text =
      Printf.sprintf "[%c%c%c%c] %s" (flag change.staged 'S')
        (flag change.unstaged 'M')
        (flag change.untracked '?')
        (flag change.conflicted '!')
        change.path;
  }

let draw_status (pane : Code_pane.t) =
  let reading = pane.model.infra.code.git_status in
  draw pane reading
    ~answer:(Infra_store.code_answer pane.model.infra reading)
    ~headline:(fun (status : Wire_infra.git_status_snapshot) ->
      Printf.sprintf "Git Status · %d changes" status.total)
    ~lines:(fun status ->
      let or_dash = Option.value ~default:"-" in
      {
        tone = Some Theme.Status_active;
        text =
          Printf.sprintf "HEAD: %s · Upstream: %s" (or_dash status.head)
            (or_dash status.upstream);
      }
      :: {
           tone = None;
           text = Printf.sprintf "Total changed paths: %d" status.total;
         }
      :: List.map change_line status.changes)

let branch_line (branch : Wire_infra.git_branch_entry) =
  let distance =
    match (branch.ahead, branch.behind) with
    | Some ahead, Some behind -> Printf.sprintf "+%d/-%d" ahead behind
    | Some ahead, None -> Printf.sprintf "+%d" ahead
    | None, Some behind -> Printf.sprintf "-%d" behind
    | None, None -> ""
  in
  {
    tone = (if branch.current then Some Theme.Status_ok else None);
    text =
      Printf.sprintf "%s %s %-8s %s"
        (if branch.current then "*" else " ")
        (Grapheme.pad_right ~width:22 branch.name)
        distance
        (H.sanitize_single_line branch.subject);
  }

let draw_branches (pane : Code_pane.t) =
  let reading = pane.model.infra.code.git_branches in
  draw pane reading
    ~answer:(Infra_store.code_answer pane.model.infra reading)
    ~headline:(fun branches ->
      Printf.sprintf "Git Branches (%d)" (List.length branches))
    ~lines:(List.map branch_line)

let worktree_line (worktree : Wire_infra.git_worktree_entry) =
  let notes =
    (if worktree.locked then [ "locked" ] else [])
    @ if worktree.prunable then [ "prunable" ] else []
  in
  {
    tone =
      (if worktree.main then Some Theme.Status_ok
       else if worktree.prunable then Some Theme.Status_attention
       else None);
    text =
      Printf.sprintf "%s %s [%s] %s %s"
        (if worktree.main then "*" else " ")
        (Grapheme.pad_right ~width:18 worktree.name)
        worktree.state
        (Option.value ~default:"-" worktree.branch)
        (String.concat " " notes);
  }

let draw_worktrees (pane : Code_pane.t) =
  let reading = pane.model.infra.code.git_worktrees in
  draw pane reading
    ~answer:(Infra_store.code_answer pane.model.infra reading)
    ~headline:(fun worktrees ->
      Printf.sprintf "Git Worktrees (%d)" (List.length worktrees))
    ~lines:(List.map worktree_line)

(* {1 Of a file} *)

let draw_blame (pane : Code_pane.t) =
  let reading = pane.model.infra.code.git_blame in
  draw pane reading
    ~answer:(Infra_store.code_file_answer pane.model.infra reading)
    ~headline:(fun (path, spans) ->
      Printf.sprintf "Git Blame · %s (%d spans)" path (List.length spans))
    ~lines:(fun (_, spans) ->
      List.map
        (fun (span : Wire_infra.git_blame_entry) ->
          let by, tone = match span.origin with
            | Uncommitted_lines ->
              Code_pane.say pane ~ko:"커밋 전 변경" ~en:"Uncommitted changes", Some Theme.Status_attention
            | Committed_lines { hash; author; authored_at } ->
              Printf.sprintf "%s  [%s]  %s" author (H.short_hash ~len:8 hash) authored_at, None
          in
          { tone; text = Printf.sprintf "L%d-%d  %s  %s"
                    span.line_start span.line_end by span.file_path })
        spans)

let draw_log (pane : Code_pane.t) =
  let reading = pane.model.infra.code.git_log in
  draw pane reading
    ~answer:(Infra_store.code_file_answer pane.model.infra reading)
    ~headline:(fun (path, commits) ->
      Printf.sprintf "Git Log · %s (%d commits)"
        (if String.equal path "" then "repo" else path)
        (List.length commits))
    ~lines:(fun (_, commits) ->
      List.map
        (fun (commit : Wire_infra.git_log_commit) ->
          {
            tone = None;
            text =
              Printf.sprintf "%s  %s  %s"
                (H.short_hash ~len:8 commit.hash)
                (Grapheme.pad_right ~width:14 commit.author)
                (H.sanitize_single_line commit.subject);
          })
        commits)
