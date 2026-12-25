module Digits = Radio_reports_digits
module Text = Radio_station.Text

type publisher =
  | Seoul
  | Yonhap
  | Khan
  | Donga

type section =
  | Local
  | Politics
  | World
  | Society
  | Culture
  | Entertainment

type t = {
  id : string;
  publisher : publisher;
  credit : string;
  address : string;
  section : section;
  lifetime : int;
  campaign : string;
}

let section_to_string = function
  | Local -> "local"
  | Politics -> "politics"
  | World -> "world"
  | Society -> "society"
  | Culture -> "culture"
  | Entertainment -> "entertainment"

let day = 24 * 3600

let seoul =
  let feed id credit address section lifetime =
    { id; publisher = Seoul; credit; address; section; lifetime; campaign = "" } in
  [ feed "seoul" "내 손안에 서울" "https://mediahub.seoul.go.kr/news/rss/" Local day;
    feed "seoul-culture" "내 손안에 서울 문화" "https://mediahub.seoul.go.kr/news/rss/06" Culture (3 * day) ]

(* A newspaper has a name of its own for each section. *)
let sections prefix publisher credit ~address ~campaign named =
  let feed (section, name) =
    { id = prefix ^ section_to_string section; publisher; credit; address = address name; section; lifetime = day;
      campaign = campaign name } in
  List.map feed named

let yonhap =
  sections "yonhap-" Yonhap "연합뉴스" ~campaign:(fun _ -> "")
    ~address:(fun name -> "https://www.yna.co.kr/rss/" ^ name ^ ".xml")
    [ Politics, "politics"; World, "international"; Society, "society"; Culture, "culture";
      Entertainment, "entertainment" ]

let khan =
  sections "khan-" Khan "경향신문"
    ~campaign:(fun name -> "/?utm_source=khan_rss&utm_medium=rss&utm_campaign=" ^ name)
    ~address:(fun name -> "https://www.khan.co.kr/rss/rssdata/" ^ name ^ ".xml")
    [ Politics, "politic_news"; World, "kh_world"; Society, "society_news"; Culture, "culture_news" ]

let donga =
  sections "donga-" Donga "동아일보" ~campaign:(fun _ -> "")
    ~address:(fun name -> "https://rss.donga.com/" ^ name ^ ".xml")
    [ Politics, "politics"; World, "international"; Society, "national"; Culture, "culture" ]

let all = seoul @ yonhap @ khan @ donga
let find id = List.find_opt (fun feed -> String.equal feed.id id) all

let letter = function 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false

let is_article publisher address =
  let follows prefix holds = match Text.after prefix address with
    | Some rest -> holds rest
    | None -> false in
  match publisher with
  | Seoul -> follows "https://mediahub.seoul.go.kr/archives/" (Digits.are ~least:1 ~most:max_int)
  | Yonhap -> follows "https://www.yna.co.kr/view/AKR" (Digits.are ~least:17 ~most:17)
  | Khan -> follows "https://www.khan.co.kr/article/" (Digits.are ~least:15 ~most:15)
  | Donga ->
    follows "https://www.donga.com/news/" (fun rest ->
      match String.split_on_char '/' rest with
      | [ section; "article"; "all"; date; number; page ] ->
        section <> "" && String.length section <= 24 && String.for_all letter section
        && Digits.are ~least:8 ~most:8 date
        && Digits.are ~least:8 ~most:10 number
        && Digits.are ~least:1 ~most:2 page
        && not (String.starts_with ~prefix:"0" page)
      | [] | _ :: _ -> false)

let page_title publisher title = match publisher with
  | Yonhap -> Option.value (Filename.chop_suffix_opt ~suffix:" | 연합뉴스" title) ~default:title
  | Seoul | Khan | Donga -> title
