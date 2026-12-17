/**
 * The words for why the server set a group, patch or template file aside. The server names the reason with a
 * code (`Patchbay_toml.refused_reason_to_string`) and GraphQL sends it as text, so a code this screen does not
 * know is shown as sent.
 */
export function refusedReasonLabel(reason: string): string {
  switch (reason) {
    case 'dir_error':
      return '폴더 읽기 실패'
    case 'invalid_filename':
      return '파일 이름 형식 오류'
    case 'io_error':
      return '파일 읽기 실패'
    case 'not_regular_file':
      return '파일이 아님'
    case 'invalid_toml':
      return 'TOML 문법 오류'
    case 'invalid_schema':
      return '항목 형식 오류'
    case 'invalid_graph':
      return '케이블 연결 규칙 위반'
    case 'walk_law':
      return 'walk 규칙 위반'
    case 'duplicate_id':
      return 'ID 중복'
    default:
      return reason
  }
}
