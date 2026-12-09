import Foundation
import PaxCore
import Testing

@Suite("系统性能零开销采样器")
struct SystemPerformanceSamplerTests {
  @Test("固定环形缓冲永不超过 48 槽且保持时间顺序")
  func fixedRingBufferBoundsAndOrder() {
    var ring = FixedSampleRing()
    for i in 1...60 {
      ring.push(Double(i))
    }
    #expect(ring.count == FixedSampleRing.capacity)
    let values = ring.orderedValues()
    #expect(values.count == 48)
    #expect(values.first == 13.0)
    #expect(values.last == 60.0)
  }

  @Test("进程内采样返回正内存、非负 CPU 与非负网络吞吐")
  func samplerReturnsValidSelfMetrics() {
    let sampler = SystemPerformanceSampler()
    let s1 = sampler.sample()
    let s2 = sampler.sample()
    #expect(s1.appMemoryBytes > 0)
    #expect(s2.appMemoryBytes > 0)
    #expect(s2.appCPUPercent >= 0)
    #expect(s2.rxBytesPerSec >= 0)
    #expect(s2.txBytesPerSec >= 0)
    #expect(s2.cpuHistory.count == 2)
    #expect(s2.memoryMBHistory.count == 2)
  }
}
