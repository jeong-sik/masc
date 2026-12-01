type lang =
  | Lang_ko
  | Lang_en

type t = {
  ko : string;
  en : string;
}

let make ~ko ~en = { ko; en }
let literal text = { ko = text; en = text }

let resolve lang t =
  match lang with
  | Lang_ko -> t.ko
  | Lang_en -> t.en

let map f t = { ko = f t.ko; en = f t.en }

let concat ~sep items =
  {
    ko = String.concat sep (List.map (fun item -> item.ko) items);
    en = String.concat sep (List.map (fun item -> item.en) items);
  }

let lang_code = function
  | Lang_ko -> "ko"
  | Lang_en -> "en"

let lang_of_code code =
  match String.lowercase_ascii (String.trim code) with
  | "ko" | "ko-kr" -> Some Lang_ko
  | "en" | "en-us" -> Some Lang_en
  | _ -> None

let equal_lang a b =
  match a, b with
  | Lang_ko, Lang_ko | Lang_en, Lang_en -> true
  | Lang_ko, Lang_en | Lang_en, Lang_ko -> false

let equal a b = String.equal a.ko b.ko && String.equal a.en b.en

module Common = struct
  let working = make ~ko:"작업 중" ~en:"Working"
  let loading = make ~ko:"불러오는 중…" ~en:"Loading…"
  let empty = make ~ko:"없음" ~en:"Empty"
  let no_data = make ~ko:"데이터 없음" ~en:"No data"
  let nothing_to_display =
    make ~ko:"표시할 내용이 없습니다." ~en:"Nothing to display."
  let select_item = make ~ko:"항목을 선택하세요." ~en:"Select an item."
  let retry = make ~ko:"다시 시도" ~en:"Retry"
  let reload = make ~ko:"다시 불러오기" ~en:"Reload"
  let apply = make ~ko:"적용" ~en:"Apply"
  let cancel = make ~ko:"취소" ~en:"Cancel"
  let close = make ~ko:"닫기" ~en:"Close"
  let reset_default = make ~ko:"기본값 복원" ~en:"Reset to default"
  let removed = make ~ko:"제거 예정" ~en:"Removed"

  let keys_summary n =
    make ~ko:(Printf.sprintf "{%d키}" n) ~en:(Printf.sprintf "{%d keys}" n)

  let items_summary n =
    make ~ko:(Printf.sprintf "[%d항목]" n) ~en:(Printf.sprintf "[%d items]" n)
end
