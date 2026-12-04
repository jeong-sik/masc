let ink = "#192b43"
let quiet = "#525f74"
let accent = "#2549bb"
let sent_background = "#eaf0ff"

let css = {|
.masc-window {
  color: #192b43;
  background-color: #f4f7fc;
  font: 14px "Inter", "Noto Sans CJK KR", "NanumBarunGothic", sans-serif;
}
.masc-sidebar {
  color: #eff4ff;
  background-color: #142138;
}
.masc-brand {
  color: inherit;
  font-size: 21px;
  font-weight: 800;
}
.masc-sidebar-label {
  color: #adbbd2;
  font-size: 12px;
  font-weight: 700;
}
.masc-roster {
  color: #e9effb;
  background-color: #142138;
}
.masc-roster.view:hover {
  background-color: #1c2c48;
}
.masc-roster.view:selected {
  color: #fff;
  background-color: #254682;
}
.masc-sidebar-button {
  color: #eff4ff;
  background: none #1f304d;
  border: 1px solid #3b4e6b;
  border-radius: 9px;
  box-shadow: none;
  text-shadow: none;
  padding: 5px 9px;
}
.masc-sidebar-button:hover {
  background-color: #2d4265;
}
.masc-login {
  color: #192b43;
  background-color: #fff;
  border: 1px solid #dfe6f3;
  border-radius: 18px;
}
.masc-chat {
  color: #192b43;
  background-color: #fff;
}
.masc-heading {
  color: #192b43;
  font-size: 22px;
  font-weight: 800;
}
.masc-muted {
  color: #525f74;
  font-size: 12px;
}
.masc-field-label {
  color: #344660;
  font-weight: 700;
  font-size: 13px;
}
.masc-header {
  background-color: #fff;
  border-bottom: 1px solid #e1e8f4;
}
.masc-composer {
  background-color: #f7f9fd;
  border-top: 1px solid #e1e8f4;
}
.masc-transcript, .masc-transcript text {
  color: #192b43;
  background-color: #fff;
  font-size: 15px;
}
.masc-entry {
  color: #192b43;
  background: none #f8faff;
  border: 1px solid #bdcbe1;
  box-shadow: none;
  border-radius: 10px;
  padding: 5px 12px;
  min-height: 32px;
}
.masc-entry:focus {
  border-color: #3156cb;
  box-shadow: 0 0 0 2px #e2eaff;
}
.masc-entry:disabled {
  color: #596579;
  background-color: #edf1f7;
}
.masc-primary, .masc-secondary {
  border-radius: 10px;
  box-shadow: none;
  text-shadow: none;
  padding: 5px 14px;
  min-height: 28px;
  font-weight: 700;
}
.masc-primary {
  color: #fff;
  background: none #3156cb;
  border: 1px solid #3156cb;
}
.masc-primary:hover {
  background-color: #2549bb;
}
.masc-primary:disabled {
  color: #515d72;
  background-color: #e5eaf4;
  border-color: #e5eaf4;
}
.masc-secondary {
  color: #30476f;
  background: none #f1f5fc;
  border: 1px solid #d5e0f1;
}
.masc-secondary:hover {
  background-color: #e7eefe;
}
.masc-notice {
  color: #774314;
  background-color: #fff4dc;
  padding: 9px 12px;
  border-radius: 9px;
}
.masc-login-choice {
  color: #253756;
  padding: 4px 0;
}
|}

let create () =
  let provider = GObj.css_provider () in
  provider#load_from_data css;
  provider

let apply provider name widget =
  let context = widget#misc#style_context in
  context#add_class name;
  context#add_provider provider 600
