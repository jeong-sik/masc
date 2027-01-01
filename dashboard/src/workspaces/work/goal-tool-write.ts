import { decodeFailed } from '../../core/transport'
import { err } from '../../lib/result'
import { confirmedToolCall, provenWriteRefusal } from './tool-receipt'

type GoalTool = 'masc_goal_measure' | 'masc_goal_upsert'

export async function confirmedGoalCall(name: GoalTool, args: Record<string, unknown>) {
  const reply = await confirmedToolCall(name, args)
  if (reply.ok || reply.error.status !== 200 || reply.error.kind === 'decode') return reply
  if (reply.error.code === 'tool_rejected' && provenWriteRefusal(name, reply.error.body)) return reply
  return err(decodeFailed('목표 전송 결과를 확인하지 못했습니다. 다시 보내기 전에 최신 기록을 확인하세요.'))
}
