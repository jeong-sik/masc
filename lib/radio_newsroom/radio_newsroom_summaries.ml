module Feeds = Radio_reports.Feeds
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_newsroom_laws
module Story = Radio_store.Story

(* A corrected article is another one, even with the same words. *)
type edition = { address : string; published : int; words : string; replaces : string option }

let same_edition first other =
  String.equal first.address other.address && Int.equal first.published other.published
  && String.equal first.words other.words && Option.equal String.equal first.replaces other.replaces

type page = {
  edition : edition;
  until : int;
  answer : string option Eio.Promise.t;
  leave : unit Eio.Promise.u;
}

type t = {
  sw : Eio.Switch.t;
  fetch : Feeds.publisher -> address:string -> headline:string -> (string, string) result;
  warn : string -> unit;
  mutable pages : page list;
}

type found = Checking | Unavailable | Summary of string

let create ~sw ~fetch ~warn = { sw; fetch; warn; pages = [] }

let lookup page =
  { Laws.lk_job = page; lk_until = page.until; lk_over = Eio.Promise.is_resolved page.answer }

let tidy t ~now =
  let there = Laws.kept (Instant.parts now) (List.map lookup t.pages) in
  let kept = List.map (fun (one : page Laws.lookup) -> one.lk_job) there in
  List.iter (fun page -> if not (List.memq page kept) then Eio.Promise.resolve page.leave ()) t.pages;
  t.pages <- kept

let read t publisher (story : Story.kept) (source : Story.source) () =
  let read = Radio_newsroom_fetch.run (fun () -> t.fetch publisher ~address:source.url ~headline:story.title) in
  Result.iter_error (fun why -> t.warn ("no summary of an article: " ^ why)) read;
  Result.to_option read

let start t edition ~until read =
  let answer, says = Eio.Promise.create () in
  let left, leave = Eio.Promise.create () in
  t.pages <- { edition; until; answer; leave } :: t.pages;
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    Eio.Promise.resolve says (Eio.Fiber.first read (fun () -> Eio.Promise.await left; None));
    `Stop_daemon)

let look t (story : Story.kept) ~now =
  tidy t ~now;
  (* Check this edition's own credit even on a cache hit. Multiple
     sections of one publisher can still use the same checked page. *)
  let eligible (source : Story.source) =
    match Feeds.find source.credit.cr_source with
    | Some feed when Instant.parts now < source.credit.cr_until && Feeds.is_article feed.publisher source.url ->
      Some (source, feed.publisher)
    | Some _ | None -> None in
  match Option.bind story.source eligible with
  | None -> Unavailable
  | Some (source, publisher) ->
    let edition =
      { address = source.url; published = Instant.parts source.published_at;
        words = String.concat " " (Json.words story.title); replaces = story.replaces } in
    match Laws.looks (fun page -> same_edition page.edition edition) Feeds.preview_concurrency (List.map lookup t.pages) with
    | Has { lk_job = page; _ } ->
      (match Eio.Promise.peek page.answer with
       | None -> Checking
       | Some None -> Unavailable
       | Some (Some summary) -> Summary summary)
    | Starts ->
      let until =
        Laws.read_again source.credit.cr_until (Instant.parts Radio_newsroom_desk.interval) (Instant.parts now) in
      start t edition ~until (read t publisher story source);
      Checking
    | Busy -> Checking
