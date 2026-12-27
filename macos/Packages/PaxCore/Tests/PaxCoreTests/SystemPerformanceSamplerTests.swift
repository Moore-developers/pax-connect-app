import Foundation
import PaxClient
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

  @Test("注入 pax-engine 自采指标后准确聚合二进程内存与 CPU 增量")
  func samplerAggregatesEngineSelfMetrics() {
    let sampler = SystemPerformanceSampler()
    let em1 = EngineMetricsSample(
      pid: 4242, privileged: true, physFootprintBytes: 32 * 1024 * 1024,
      cpuTimeNS: 1_000_000_000, goHeapInuseBytes: 12 * 1024 * 1024, goroutines: 48)
    let s1 = sampler.sample(engineMetrics: em1)
    #expect(s1.daemonFound)
    #expect(s1.enginePID == 4242)
    #expect(s1.enginePrivileged)
    #expect(s1.daemonMemoryBytes == 32 * 1024 * 1024)
    #expect(s1.totalMemoryBytes == s1.appMemoryBytes + s1.daemonMemoryBytes)

    Thread.sleep(forTimeInterval: 0.05)
    let em2 = EngineMetricsSample(
      pid: 4242, privileged: true, physFootprintBytes: 34 * 1024 * 1024,
      cpuTimeNS: 1_010_000_000, goHeapInuseBytes: 13 * 1024 * 1024, goroutines: 50)
    let s2 = sampler.sample(engineMetrics: em2)
    #expect(s2.daemonFound)
    #expect(s2.daemonCPUPercent > 0)
    #expect(s2.daemonMemoryBytes == 34 * 1024 * 1024)
    #expect(s2.daemonCPUHistory.count == 2)
    #expect(s2.daemonMemoryMBHistory.count == 2)
  }

  @Test("释放温度采样客户端后可再次正常采样")
  func releaseThermalReaderAndResample() {
    let sampler = SystemPerformanceSampler()
    let (rx, tx) = sampler.sampleNetworkThroughput()
    #expect(rx >= 0 && tx >= 0)
    for _ in 0..<5 {
      let snap = sampler.sample()
      #expect(snap.appMemoryBytes > 0)
    }
    sampler.releaseThermalReader()
    let after = sampler.sample()
    #expect(after.appMemoryBytes > 0)
  }
}
