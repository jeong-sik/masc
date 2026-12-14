let fixed_now =
  match Ptime.of_date_time ((2026, 12, 14), ((5, 0, 0), 0)) with
  | Some t -> t
  | None -> Alcotest.fail "fixed test timestamp invalid"
;;

let test_credentials =
  match
    S3_sigv4.validate_credentials
      ~access_key_id:"TESTKEYID00000000001"
      ~secret_access_key:"test-secret-access-key-masc-sigv4-0001"
  with
  | Ok creds -> creds
  | Error e -> Alcotest.fail (S3_sigv4.config_error_to_string e)
;;

let header_value name headers =
  List.find_map
    (fun (k, v) -> if String.equal (String.lowercase_ascii k) name then Some v else None)
    headers
;;

let test_config_validation () =
  let ok_cfg =
    S3_sigv4.validate_config
      ~provider:S3_sigv4.Cloudflare_r2
      ~endpoint:"https://acct123.r2.cloudflarestorage.com/"
      ~region:"auto"
      ~bucket:"studio-assets"
      ~prefix:"team/renders"
      ()
  in
  (match ok_cfg with
   | Ok cfg ->
       Alcotest.(check string) "normalized endpoint strips trailing slash"
         "https://acct123.r2.cloudflarestorage.com" cfg.endpoint;
       Alcotest.(check string) "display URI includes prefix"
         "s3://studio-assets/team/renders" (S3_sigv4.display_uri cfg);
       Alcotest.(check string) "directory prefix joins segments"
         "team/renders/sub/" (S3_sigv4.directory_prefix cfg ~directory:[ "sub" ]);
       Alcotest.(check string) "object key joins leaf"
         "team/renders/sub/note.md"
         (S3_sigv4.object_key cfg ~directory:[ "sub" ] ~name:"note.md")
   | Error e -> Alcotest.fail (S3_sigv4.config_error_to_string e));
  let expect_err label expected res =
    Alcotest.(check bool) label true (res = Error expected)
  in
  expect_err "http rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.Aws_s3
       ~endpoint:"http://s3.us-east-1.amazonaws.com" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "userinfo rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.Aws_s3
       ~endpoint:"https://user:pass@s3.us-east-1.amazonaws.com" ~region:"us-east-1"
       ~bucket:"my-bucket" ());
  expect_err "localhost rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://localhost:9000" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "ip literal endpoint rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://169.254.169.254" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "octal ipv4 endpoint rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://0177.0.0.1" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "hex ipv4 endpoint rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://0x7f.0.0.1" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "short ipv4 endpoint rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://127.1" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "bare colon port rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://acct.r2.cloudflarestorage.com:" ~region:"auto" ~bucket:"my-bucket" ());
  expect_err "overflowing port rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://acct.r2.cloudflarestorage.com:99999999999999999999"
       ~region:"auto" ~bucket:"my-bucket" ());
  expect_err "percent-encoded host rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://acct%2er2.cloudflarestorage.com" ~region:"auto" ~bucket:"my-bucket" ());
  expect_err "endpoint with path rejected" S3_sigv4.Invalid_endpoint
    (S3_sigv4.validate_config ~provider:S3_sigv4.S3_compatible
       ~endpoint:"https://storage.example.com/extra" ~region:"us-east-1" ~bucket:"my-bucket" ());
  expect_err "uppercase bucket rejected" S3_sigv4.Invalid_bucket
    (S3_sigv4.validate_config ~provider:S3_sigv4.Aws_s3
       ~endpoint:"https://s3.us-east-1.amazonaws.com" ~region:"us-east-1" ~bucket:"BadBucket" ());
  expect_err "ipv4-shaped bucket rejected" S3_sigv4.Invalid_bucket
    (S3_sigv4.validate_config ~provider:S3_sigv4.Aws_s3
       ~endpoint:"https://s3.us-east-1.amazonaws.com" ~region:"us-east-1" ~bucket:"192.168.1.1" ());
  expect_err "dotted bucket rejected in virtual-hosted mode" S3_sigv4.Invalid_bucket
    (S3_sigv4.validate_config ~provider:S3_sigv4.Aws_s3
       ~endpoint:"https://s3.us-east-1.amazonaws.com" ~region:"us-east-1"
       ~bucket:"assets.example.com" ~addressing:S3_sigv4.Virtual_hosted ());
  expect_err "dotdot prefix rejected" S3_sigv4.Invalid_prefix
    (S3_sigv4.validate_config ~provider:S3_sigv4.Cloudflare_r2
       ~endpoint:"https://acct123.r2.cloudflarestorage.com" ~region:"auto"
       ~bucket:"studio-assets" ~prefix:"a/../b" ());
  expect_err "leading slash prefix rejected" S3_sigv4.Invalid_prefix
    (S3_sigv4.validate_config ~provider:S3_sigv4.Cloudflare_r2
       ~endpoint:"https://acct123.r2.cloudflarestorage.com" ~region:"auto"
       ~bucket:"studio-assets" ~prefix:"/masc" ());
  expect_err "slash in access key id rejected" S3_sigv4.Invalid_credentials
    (S3_sigv4.validate_credentials ~access_key_id:"TEST/INJECTED"
       ~secret_access_key:"valid-secret");
  expect_err "newline in secret rejected" S3_sigv4.Invalid_credentials
    (S3_sigv4.validate_credentials ~access_key_id:"TESTKEYID00000000001"
       ~secret_access_key:"secret\ninjected");
  Alcotest.(check string) "access key hint masks all but last 4"
    "****0001" (S3_sigv4.access_key_hint "TESTKEYID00000000001");
  Alcotest.(check string) "short key hint hides full key"
    "****" (S3_sigv4.access_key_hint "short")
;;

let test_sigv4_golden_vectors () =
  (* Vector 1: Cloudflare R2 ListObjectsV2 (path-style, region="auto", UTF-8 + space prefix). *)
  let r2_cfg =
    Result.get_ok
      (S3_sigv4.validate_config
         ~provider:S3_sigv4.Cloudflare_r2
         ~endpoint:"https://acct123.r2.cloudflarestorage.com"
         ~region:"auto"
         ~bucket:"studio-assets"
         ())
  in
  let req1 =
    S3_sigv4.build_list_objects_v2
      ~now:fixed_now
      ~config:r2_cfg
      ~credentials:test_credentials
      ~prefix:"팀 자료/"
      ~delimiter:"/"
      ~max_keys:100
      ()
  in
  Alcotest.(check (option string)) "V1 R2 ListObjectsV2 Authorization matches reference"
    (Some "AWS4-HMAC-SHA256 Credential=TESTKEYID00000000001/20261214/auto/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=83cd722ecf6d3eb1a923d2ed59dc296b3bbeaf164c9250ff37440ba65d1e782f")
    (header_value "authorization" req1.headers);
  Alcotest.(check string) "V1 canonical query is sorted and RFC3986 encoded"
    "https://acct123.r2.cloudflarestorage.com/studio-assets?delimiter=%2F&list-type=2&max-keys=100&prefix=%ED%8C%80%20%EC%9E%90%EB%A3%8C%2F"
    req1.url;

  (* Vector 2: AWS S3 virtual-hosted GetObject with UTF-8 + parentheses + spaces. *)
  let aws_cfg =
    Result.get_ok
      (S3_sigv4.validate_config
         ~provider:S3_sigv4.Aws_s3
         ~endpoint:"https://s3.ap-northeast-2.amazonaws.com"
         ~region:"ap-northeast-2"
         ~bucket:"masc-shared"
         ~addressing:S3_sigv4.Virtual_hosted
         ())
  in
  let req2 =
    S3_sigv4.build_get_object
      ~now:fixed_now
      ~config:aws_cfg
      ~credentials:test_credentials
      ~key:"renders/최종 보고서 (v1).txt"
      ()
  in
  Alcotest.(check string) "V2 virtual-hosted host"
    "masc-shared.s3.ap-northeast-2.amazonaws.com" req2.host;
  Alcotest.(check (option string)) "V2 S3 virtual-hosted GET Authorization matches reference"
    (Some "AWS4-HMAC-SHA256 Credential=TESTKEYID00000000001/20261214/ap-northeast-2/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=5789562fa978a98167c368d511db698d5857d82f5860485eac503d54a68f3ca1")
    (header_value "authorization" req2.headers);

  (* Vector 3: Cloudflare R2 exclusive PUT with If-None-Match: * and real payload hash. *)
  let req3 =
    S3_sigv4.build_put_object_exclusive
      ~now:fixed_now
      ~config:r2_cfg
      ~credentials:test_credentials
      ~key:"masc/notes.md"
      ~body:"hello r2\n"
      ()
  in
  Alcotest.(check (option string)) "V3 payload SHA-256 bound in header"
    (Some "a0455c221b23d13df3054c5ab80a86ed34443655930de1fb35dd96f9c13569cf")
    (header_value "x-amz-content-sha256" req3.headers);
  Alcotest.(check (option string)) "V3 R2 exclusive PUT Authorization matches reference"
    (Some "AWS4-HMAC-SHA256 Credential=TESTKEYID00000000001/20261214/auto/s3/aws4_request, SignedHeaders=content-type;host;if-none-match;x-amz-content-sha256;x-amz-date, Signature=b7193e9194bf9062ab735f04054a8d0f55967dc1890b41098b9bf6738e14cb05")
    (header_value "authorization" req3.headers);
  Alcotest.(check (option string)) "V3 sends If-None-Match: *"
    (Some "*") (header_value "if-none-match" req3.headers)
;;

let test_xml_parsing () =
  let xml =
    {|<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <Name>studio-assets</Name>
  <Prefix>masc/</Prefix>
  <IsTruncated>true</IsTruncated>
  <NextContinuationToken>tok-page-2</NextContinuationToken>
  <Contents>
    <Key>masc/ lead &amp; trail .txt</Key>
    <Size>42</Size>
    <Owner><ID>ignored</ID></Owner>
  </Contents>
  <Contents>
    <Key>masc/report.pdf</Key>
    <Size>1024</Size>
  </Contents>
  <CommonPrefixes>
    <Prefix>masc/renders/</Prefix>
  </CommonPrefixes>
</ListBucketResult>|}
  in
  (match S3_sigv4.parse_list_objects_v2 xml with
   | Ok parsed ->
       Alcotest.(check bool) "truncated flag" true parsed.is_truncated;
       Alcotest.(check (option string)) "continuation token"
         (Some "tok-page-2") parsed.next_continuation_token;
       Alcotest.(check (list string)) "common prefixes"
         [ "masc/renders/" ] parsed.common_prefixes;
       Alcotest.(check (list (pair string int))) "objects preserve whitespace & entities"
         [ "masc/ lead & trail .txt", 42; "masc/report.pdf", 1024 ]
         (List.map (fun (e : S3_sigv4.list_entry) -> e.key, e.size) parsed.objects)
   | Error msg -> Alcotest.fail msg);
  let dtd_xml =
    {|<?xml version="1.0"?><!DOCTYPE foo [<!ENTITY xxe "bad">]><ListBucketResult/>|}
  in
  Alcotest.(check bool) "DTD declaration refused" true
    (Result.is_error (S3_sigv4.parse_list_objects_v2 dtd_xml));
  let nested_leaf_xml =
    {|<ListBucketResult><Contents><Key>foo<x/>bar</Key><Size>1</Size></Contents></ListBucketResult>|}
  in
  Alcotest.(check bool) "nested child inside leaf tag refused" true
    (Result.is_error (S3_sigv4.parse_list_objects_v2 nested_leaf_xml));
  let hex_size_xml =
    {|<ListBucketResult><Contents><Key>a</Key><Size>0x10</Size></Contents></ListBucketResult>|}
  in
  Alcotest.(check bool) "non-decimal Size refused" true
    (Result.is_error (S3_sigv4.parse_list_objects_v2 hex_size_xml));
  let err_xml =
    {|<?xml version="1.0" encoding="UTF-8"?>
<Error>
  <Code>PreconditionFailed</Code>
  <Message>At least one of the pre-conditions you specified did not hold</Message>
  <RequestId>req-1</RequestId>
</Error>|}
  in
  (match S3_sigv4.parse_error err_xml with
   | Some e ->
       Alcotest.(check string) "error code" "PreconditionFailed" e.code;
       Alcotest.(check bool) "error message non-empty" true (String.length e.message > 0)
   | None -> Alcotest.fail "expected parsed S3 error");
  Alcotest.(check bool) "whitespace-only error Code returns None" true
    (S3_sigv4.parse_error "<Error><Code>   </Code><Message>x</Message></Error>" = None);
  Alcotest.(check bool) "nested child in error Code returns None" true
    (S3_sigv4.parse_error "<Error><Code>Access<x/>Denied</Code></Error>" = None);
  let long_korean_err =
    "<Error><Code>AccessDenied</Code><Message>" ^ String.concat "" (List.init 100 (fun _ -> "한글")) ^ "</Message></Error>"
  in
  (match S3_sigv4.parse_error long_korean_err with
   | Some e ->
       Alcotest.(check bool) "truncated Korean error stays valid UTF-8" true
         (String.is_valid_utf_8 e.message && String.length e.message <= 256)
   | None -> Alcotest.fail "expected parsed UTF-8 S3 error");
  Alcotest.(check bool) "non-error XML returns None" true
    (S3_sigv4.parse_error "<ListBucketResult/>" = None)
;;

let () =
  Alcotest.run "S3 SigV4"
    [ "validation", [ Alcotest.test_case "endpoint, bucket, region, prefix, credentials" `Quick test_config_validation ]
    ; "signing", [ Alcotest.test_case "AWS SigV4 golden vectors (R2 + AWS S3 + PUT)" `Quick test_sigv4_golden_vectors ]
    ; "xml", [ Alcotest.test_case "ListObjectsV2 and Error XML decoding" `Quick test_xml_parsing ]
    ]
;;
