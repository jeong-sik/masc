/**
 * The harness's expected requests on main (RFC a-notice-names-the-read-that-changed §5.2 item 3).
 * A layer PR changes only the steps whose requests it changes. Each step lists `read get/notModified`
 * for the five reads it sent between its time and the next step's; a read with no request is left out.
 * The fake server sends a step's frames together; in the app a worker's notice (`via`) can come later and
 * cost one more request.
 * `missed` lists `step read` pairs the harness counts as missed updates (T5). `disruptions` sums the
 * requests of S2's two disruptions (T6): the transport loss, and the replay gap from its EOF to the
 * resumed connection.
 */
import type { ScriptName } from './observer-notice-script'

export type ScreenName = 'lanes' | 'pulse'
export type DisruptionGroup = 'transport_loss' | 'replay_gap'

export interface ExpectedRun {
  readonly steps: Readonly<Record<string, string>>
  readonly missed: readonly string[]
  readonly disruptions: Readonly<Partial<Record<DisruptionGroup, string>>>
}

export const EXPECTED: Readonly<Record<ScreenName, Readonly<Record<ScriptName, ExpectedRun>>>> = {
  lanes: {
    S0: {
      steps: {
        's0.turn_preview': '',
        's0.chat_appended': '',
        's0.tool_call': '',
        's0.agent_core': '',
        's0.telemetry_sample': '',
        's0.memory_health': 'patchbay 1/1',
        's0.async_requests': '',
        's0.tool_approval_mode': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/1',
        's0.gate_rules': 'tool_approvals 1/1, gate_queue 1/1',
        's0.keeper_asks': 'tool_approvals 1/1, gate_queue 1/1',
        's0.k2_plain_line_in': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/1',
        's0.k2_plain_line_cancel': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/1',
        's0.board': '',
        's0.shell_same_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {},
    },
    S1: {
      steps: {
        's1.approval_wait_open': 'patchbay 1/1, tool_approvals 1/0, gate_queue 1/1',
        's1.approval_wait_settle': 'patchbay 1/1, tool_approvals 1/0, gate_queue 1/1',
        's1.gate_submit': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/0',
        's1.gate_resolve': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/0',
        's1.disk_step': 'host_disk 1/0',
        's1.member_lamp_pause': 'patchbay 1/0, host_disk 1/1',
        's1.member_lamp_resume': 'patchbay 1/0, host_disk 1/1',
        's1.cable_line_in': 'patchbay 2/1, tool_approvals 1/1, gate_queue 1/1',
        's1.k2_turn_takes_line': 'patchbay 1/0, host_disk 1/1, tool_approvals 1/1, gate_queue 1/1',
        's1.cable_line_in_again': 'patchbay 2/1, tool_approvals 1/1, gate_queue 1/1',
        's1.operator_cancels_cable_line': 'patchbay 1/0, tool_approvals 1/1, gate_queue 1/1',
        's1.bystander_turn_1': 'patchbay 1/1, host_disk 1/1',
        's1.bystander_turn_2': 'patchbay 1/1, host_disk 1/1',
        's1.bystander_turn_3': 'patchbay 1/1, host_disk 1/1',
        's1.shell_changed_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {},
    },
    S2: {
      steps: {
        's1.approval_wait_open': 'patchbay 1/1, tool_approvals 1/0, gate_queue 1/1',
        's1.approval_wait_settle': 'patchbay 1/1, tool_approvals 1/0, gate_queue 1/1',
        's1.gate_submit': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/0',
        's1.gate_resolve': 'patchbay 1/1, tool_approvals 1/1, gate_queue 1/0',
        's1.disk_step': 'host_disk 1/0',
        's1.member_lamp_pause': 'patchbay 1/0, host_disk 1/1',
        's1.member_lamp_resume': 'patchbay 1/0, host_disk 1/1',
        's2.transport_loss': 'patchbay 3/3, host_disk 2/2, tool_approvals 1/1, gate_queue 1/1',
        's1.cable_line_in': 'patchbay 2/1, tool_approvals 1/1, gate_queue 1/1',
        's1.k2_turn_takes_line': 'patchbay 1/0, host_disk 1/1, tool_approvals 1/1, gate_queue 1/1',
        's2.gap_open': 'patchbay 2/2, host_disk 1/1',
        's2.k2_turn_during_gap': '',
        's2.gap_close': 'patchbay 3/2, host_disk 2/2, tool_approvals 1/1, gate_queue 1/1',
        's1.cable_line_in_again': 'patchbay 2/1, tool_approvals 1/1, gate_queue 1/1',
        's1.operator_cancels_cable_line': 'patchbay 1/0, tool_approvals 1/1, gate_queue 1/1',
        's1.bystander_turn_1': 'patchbay 1/1, host_disk 1/1',
        's1.bystander_turn_2': 'patchbay 1/1, host_disk 1/1',
        's1.bystander_turn_3': 'patchbay 1/1, host_disk 1/1',
        's1.shell_changed_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {
        transport_loss: 'patchbay 3/3, host_disk 2/2, tool_approvals 1/1, gate_queue 1/1',
        replay_gap: 'patchbay 5/4, host_disk 3/3, tool_approvals 1/1, gate_queue 1/1',
      },
    },
  },
  pulse: {
    S0: {
      steps: {
        's0.turn_preview': '',
        's0.chat_appended': '',
        's0.tool_call': 'tool_approvals 1/1, pulse_keepers 1/1',
        's0.agent_core': '',
        's0.telemetry_sample': '',
        's0.memory_health': 'tool_approvals 1/1, pulse_keepers 1/1',
        's0.async_requests': '',
        's0.tool_approval_mode': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's0.gate_rules': 'tool_approvals 1/1, gate_queue 1/1',
        's0.keeper_asks': 'tool_approvals 1/1, gate_queue 1/1',
        's0.k2_plain_line_in': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's0.k2_plain_line_cancel': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's0.board': '',
        's0.shell_same_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {},
    },
    S1: {
      steps: {
        's1.approval_wait_open': 'tool_approvals 2/1, gate_queue 1/1, pulse_keepers 1/1',
        's1.approval_wait_settle': 'tool_approvals 2/1, gate_queue 1/1, pulse_keepers 1/1',
        's1.gate_submit': 'tool_approvals 2/2, gate_queue 1/0, pulse_keepers 1/1',
        's1.gate_resolve': 'tool_approvals 2/2, gate_queue 1/0, pulse_keepers 1/1',
        's1.disk_step': 'host_disk 1/0',
        's1.member_lamp_pause': 'host_disk 1/1, pulse_keepers 1/0',
        's1.member_lamp_resume': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.cable_line_in': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.k2_turn_takes_line': 'host_disk 1/1, tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/0',
        's1.cable_line_in_again': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.operator_cancels_cable_line': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.bystander_turn_1': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.bystander_turn_2': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.bystander_turn_3': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.shell_changed_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {},
    },
    S2: {
      steps: {
        's1.approval_wait_open': 'tool_approvals 2/1, gate_queue 1/1, pulse_keepers 1/1',
        's1.approval_wait_settle': 'tool_approvals 2/1, gate_queue 1/1, pulse_keepers 1/1',
        's1.gate_submit': 'tool_approvals 2/2, gate_queue 1/0, pulse_keepers 1/1',
        's1.gate_resolve': 'tool_approvals 2/2, gate_queue 1/0, pulse_keepers 1/1',
        's1.disk_step': 'host_disk 1/0',
        's1.member_lamp_pause': 'host_disk 1/1, pulse_keepers 1/0',
        's1.member_lamp_resume': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's2.transport_loss': 'host_disk 2/2, tool_approvals 2/2, gate_queue 1/1, pulse_keepers 2/2',
        's1.cable_line_in': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.k2_turn_takes_line': 'host_disk 1/1, tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/0',
        's2.gap_open': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/1',
        's2.k2_turn_during_gap': '',
        's2.gap_close': 'host_disk 2/2, tool_approvals 2/2, gate_queue 1/1, pulse_keepers 2/1',
        's1.cable_line_in_again': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.operator_cancels_cable_line': 'tool_approvals 2/2, gate_queue 1/1, pulse_keepers 1/1',
        's1.bystander_turn_1': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.bystander_turn_2': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.bystander_turn_3': 'host_disk 1/1, tool_approvals 1/1, pulse_keepers 1/0',
        's1.shell_changed_body': 'host_disk 1/1',
      },
      missed: [],
      disruptions: {
        transport_loss: 'host_disk 2/2, tool_approvals 2/2, gate_queue 1/1, pulse_keepers 2/2',
        replay_gap: 'host_disk 3/3, tool_approvals 3/3, gate_queue 1/1, pulse_keepers 3/2',
      },
    },
  },
}
