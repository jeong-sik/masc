import { describe, expect, it } from 'vitest'
import { decodeDiskObservation } from '../../shell/shell-state'
import { diskReasonCodes, diskReasonText } from './disk-warning'

describe('disk reasons', () => {
  it('reads the reasons the server writes into words and keeps an unknown one as written', () => {
    const decoded = decodeDiskObservation({
      status_reasons: ['storage_space_exhausted_enospc', 'critical_disk_space', '  ', 'inode_pressure'],
    })
    expect(decoded?.statusReasons.map(diskReasonText)).toEqual([
      '최근 공간 부족 오류(ENOSPC)',
      '여유 공간이 매우 적음',
      'inode_pressure',
    ])
    expect(diskReasonCodes(decoded?.statusReasons ?? [])).toBe(
      'storage_space_exhausted_enospc · critical_disk_space · inode_pressure',
    )
  })
})
