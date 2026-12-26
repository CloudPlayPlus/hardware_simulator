#pragma once

#include "dispatcher.h"

namespace hardware_simulator::host_input {

// Dart UI 及诊断的共享快照布局，调用方保证绑定存活。
template <typename Inputs>
int ProbeInputs(Inputs& inputs, int id, int64_t ticket, double* values, int count) {
  if (values && count < 18) return -1;
  Snapshot s;
  const auto status = inputs.dispatcher.Probe(
      id, ticket, values ? &s : nullptr, values && count >= 30);
  if (status == 1 && values) {
    values[0] = static_cast<double>(s.moves);
    values[1] = s.x;
    values[2] = s.y;
    values[3] = s.left ? 1 : 0;
    values[4] = static_cast<double>(s.interactions);
    values[5] = static_cast<double>(s.releases);
    values[6] = static_cast<double>(s.counts.received);
    values[7] = static_cast<double>(s.counts.rejected);
    values[8] = static_cast<double>(s.counts.discarded);
    values[9] = static_cast<double>(s.counts.submitted);
    values[10] = static_cast<double>(s.counts.peak);
    values[11] = static_cast<double>(s.counts.wait_us);
    values[12] = static_cast<double>(s.counts.total_us);
    values[13] = static_cast<double>(s.counts.tail_us);
    values[14] = static_cast<double>(inputs.local.load());
    values[15] = static_cast<double>(inputs.queued.load());
    values[16] = static_cast<double>(inputs.failed.load());
    values[17] = static_cast<double>(inputs.unmapped.load());
    // 原有 UI 快照只读前 18 项。启用诊断时才计算分位数。
    if (count >= 30) {
      values[18] = static_cast<double>(s.counts.coalesced);
      values[19] = static_cast<double>(s.counts.abs_received);
      values[20] = static_cast<double>(s.counts.abs_processed);
      values[21] = static_cast<double>(s.counts.depth);
      values[22] = static_cast<double>(s.counts.in_flight);
      values[23] = static_cast<double>(s.counts.wait50);
      values[24] = static_cast<double>(s.counts.wait95);
      values[25] = static_cast<double>(s.counts.wait_max);
      values[26] = static_cast<double>(s.counts.total50);
      values[27] = static_cast<double>(s.counts.total95);
      values[28] = static_cast<double>(s.counts.total_max);
      values[29] = static_cast<double>(s.counts.last_abs);
    }
  }
  return status;
}
}  // namespace hardware_simulator::host_input
