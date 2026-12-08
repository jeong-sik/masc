/**
 * Typed mapper from Relay-generated GraphQL `AgentStatus` enum into Runtime
 * workspace domain status values.
 */

export type MappedAgentStatus = 'active' | 'busy' | 'listening' | 'inactive'

export function mapRelayAgentStatus(status: string): MappedAgentStatus {
  switch (status) {
    case 'ACTIVE':
      return 'active'
    case 'BUSY':
      return 'busy'
    case 'LISTENING':
      return 'listening'
    case 'INACTIVE':
      return 'inactive'
    default:
      throw new Error(`알 수 없는 AgentStatus 값: ${status}`)
  }
}
