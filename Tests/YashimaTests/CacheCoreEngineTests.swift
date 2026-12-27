import Foundation
import Testing
@testable import Yashima

@Test func coreEngineReturnsMemoryHitWithoutStorageOrGenerator() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("memory-hit")
        let codec = UTF8StringCodec()

        let generated = try await engine.resolve(for: key, codec: codec) {
            "cached"
        }
        try await storage.removeAll()

        let counter = CallCounter()
        let resolved = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "regenerated"
        }

        #expect(generated.source == .generated)
        #expect(resolved.value == "cached")
        #expect(resolved.source == .memory)
        #expect(await counter.count == 0)
    }
}

@Test func coreEngineReturnsStorageHitWithoutGeneratorAndPromotesToMemory() async throws {
    try await withCoreEngine { engine, memory, storage, _ in
        let key = coreKey("storage-hit")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        try await storage.store(Data("stored".utf8), for: identity, cost: 6)

        let counter = CallCounter()
        let resolved = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "generated"
        }

        try await storage.removeAll()
        let promoted = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "regenerated"
        }
        let snapshot = await memory.snapshot()

        #expect(resolved.value == "stored")
        #expect(resolved.source == .storage)
        #expect(promoted.value == "stored")
        #expect(promoted.source == .memory)
        #expect(snapshot.entryCount == 1)
        #expect(snapshot.totalCost == 6)
        #expect(await counter.count == 0)
    }
}

@Test func coreEngineGeneratesOnceOnFullMissAndStoresValue() async throws {
    try await withCoreEngine { engine, _, storage, rootDirectory in
        let key = coreKey("full-miss")
        let codec = UTF8StringCodec()
        let counter = CallCounter()

        let resolved = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "fresh"
        }

        let newMemory = MemoryCacheStore()
        let newStorage = StorageCacheStore(rootDirectory: rootDirectory)
        let newEngine = CacheCoreEngine(memory: newMemory, storage: newStorage)
        let persisted = try await newEngine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "regenerated"
        }
        let storageLocation = await storage.location(for: CacheEntryIdentity(key: key, codec: codec))

        #expect(resolved.value == "fresh")
        #expect(resolved.source == .generated)
        #expect(persisted.value == "fresh")
        #expect(persisted.source == .storage)
        #expect(fileExists(at: storageLocation.dataURL))
        #expect(fileExists(at: storageLocation.metadataURL))
        #expect(await counter.count == 1)
    }
}

@Test func coreEngineCoalescesConcurrentRequestsWithSingleFlight() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("single-flight")
        let codec = UTF8StringCodec()
        let counter = CallCounter()

        let resolvedValues = try await withThrowingTaskGroup(of: CacheCoreResolved<String>.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await engine.resolve(for: key, codec: codec) {
                        let invocation = await counter.increment()
                        try await Task.sleep(nanoseconds: 100_000_000)
                        return "shared-\(invocation)"
                    }
                }
            }

            var results: [CacheCoreResolved<String>] = []
            for try await result in group {
                results.append(result)
            }
            return results
        }

        #expect(resolvedValues.count == 20)
        #expect(resolvedValues.allSatisfy { $0.value == "shared-1" })
        #expect(resolvedValues.allSatisfy { $0.source == .generated })
        #expect(resolvedValues.contains { $0.wasSharedGeneration })
        #expect(await counter.count == 1)
    }
}

@Test func coreEngineCancelledWaiterDoesNotCancelProducerWhenOtherWaitersRemain() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("partial-cancel")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let gate = AsyncGate()
        let options = CacheCoreOptions(singleFlightPolicy: .cancelWhenNoWaiters)

        let first = Task {
            try await engine.resolve(for: key, codec: codec, options: options) {
                let invocation = await counter.increment()
                await gate.wait()
                return "shared-\(invocation)"
            }
        }
        await counter.waitUntil(1)

        let second = Task {
            try await engine.resolve(for: key, codec: codec, options: options) {
                let invocation = await counter.increment()
                await gate.wait()
                return "shared-\(invocation)"
            }
        }

        try await Task.sleep(nanoseconds: 20_000_000)
        first.cancel()
        await expectCancellation(from: first)
        await gate.open()

        let resolved = try await second.value
        #expect(resolved.value == "shared-1")
        #expect(resolved.wasSharedGeneration)
        #expect(await counter.count == 1)
    }
}

@Test func coreEngineCancelsProducerWhenNoWaitersRemainAndAllowsRegeneration() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("all-cancel")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let probe = CancellationProbe()
        let options = CacheCoreOptions(singleFlightPolicy: .cancelWhenNoWaiters)

        let first = Task {
            try await engine.resolve(for: key, codec: codec, options: options) {
                _ = await counter.increment()
                do {
                    while true {
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                } catch is CancellationError {
                    await probe.markObserved()
                    throw CancellationError()
                }
            }
        }
        await counter.waitUntil(1)

        let second = Task {
            try await engine.resolve(for: key, codec: codec, options: options) {
                _ = await counter.increment()
                do {
                    while true {
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                } catch is CancellationError {
                    await probe.markObserved()
                    throw CancellationError()
                }
            }
        }

        try await Task.sleep(nanoseconds: 20_000_000)
        first.cancel()
        second.cancel()

        await expectCancellation(from: first)
        await expectCancellation(from: second)
        try await probe.waitUntilObserved()

        let regenerated = try await engine.resolve(for: key, codec: codec, options: options) {
            let invocation = await counter.increment()
            return "fresh-\(invocation)"
        }

        #expect(regenerated.value == "fresh-2")
        #expect(regenerated.source == .generated)
        #expect(await counter.count == 2)
    }
}

@Test func coreEngineDoesNotStoreNonCooperativeCancelledGeneratorResult() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("cancelled-result")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()
        let returned = AsyncGate()
        let options = CacheCoreOptions(singleFlightPolicy: .cancelWhenNoWaiters)

        let task = Task {
            try await engine.resolve(for: key, codec: codec, options: options) {
                _ = await counter.increment()
                try? await Task.sleep(nanoseconds: 50_000_000)
                await returned.open()
                return "should-not-be-cached"
            }
        }

        await counter.waitUntil(1)
        task.cancel()
        await expectCancellation(from: task)
        await returned.wait()

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                "should-not-run"
            }
            Issue.record("Expected cancelled generation not to be cached.")
        } catch CacheCoreError.cacheMiss {
        }

        let stored = try await storage.loadData(for: identity)
        #expect(stored == nil)
    }
}

@Test func coreEngineDisabledSingleFlightRunsIndependentGenerators() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("single-flight-disabled")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let gate = AsyncGate()
        let taskCount = 6
        let options = CacheCoreOptions(singleFlightPolicy: .disabled)

        let values = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<taskCount {
                group.addTask {
                    let resolved = try await engine.resolve(for: key, codec: codec, options: options) {
                        let invocation = await counter.increment()
                        if invocation == taskCount {
                            await gate.open()
                        }
                        await gate.wait()
                        return "generated-\(invocation)"
                    }
                    #expect(!resolved.wasSharedGeneration)
                    return resolved.value
                }
            }

            var values: [String] = []
            for try await value in group {
                values.append(value)
            }
            return values
        }

        #expect(Set(values).count == taskCount)
        #expect(await counter.count == taskCount)
    }
}

@Test func coreEngineDoesNotSaveWhenGeneratorThrows() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("throwing-generator")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)

        do {
            _ = try await engine.resolve(for: key, codec: codec) {
                throw CoreEngineTestError.generator
            }
            Issue.record("Expected generator error to be thrown.")
        } catch CoreEngineTestError.generator {
        }

        let stored = try await storage.loadData(for: identity)
        #expect(stored == nil)

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                "should-not-run"
            }
            Issue.record("Expected cache miss after generator failure.")
        } catch CacheCoreError.cacheMiss {
        }
    }
}

@Test func coreEngineCacheOnlyPolicyDoesNotRunGenerator() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let counter = CallCounter()

        do {
            _ = try await engine.resolve(
                for: coreKey("cache-only-miss"),
                codec: UTF8StringCodec(),
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                await counter.increment()
                return "generated"
            }
            Issue.record("Expected cache-only miss to throw.")
        } catch CacheCoreError.cacheMiss {
        }

        #expect(await counter.count == 0)
    }
}

@Test(arguments: [CacheSingleFlightPolicy.share, .cancelWhenNoWaiters])
func coreEngineCacheOnlyLookupDoesNotWaitForInFlightGeneration(
    policy: CacheSingleFlightPolicy
) async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("cache-only-during-generation")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let gate = AsyncGate()

        let producer = Task {
            try await engine.resolve(for: key, codec: codec, options: .init(singleFlightPolicy: policy)) {
                await counter.increment()
                await gate.wait()
                return "generated"
            }
        }
        await counter.waitUntil(1)

        let timeout = openAfterTimeout(gate)
        await #expect(throws: CacheCoreError.cacheMiss) {
            try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly, singleFlightPolicy: policy)
            ) {
                "should-not-run"
            }
        }
        timeout.cancel()
        await gate.open()

        let generated = try await producer.value
        #expect(generated.value == "generated")
        #expect(await counter.count == 1)
    }
}

@Test func coreEngineCacheOnlyLookupReturnsExistingValueDuringRefresh() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("cache-only-during-refresh")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let gate = AsyncGate()
        try await engine.store("old", for: key, codec: codec)

        let refresh = Task {
            try await engine.resolve(for: key, codec: codec, options: .init(lookupPolicy: .refresh)) {
                await counter.increment()
                await gate.wait()
                return "new"
            }
        }
        await counter.waitUntil(1)

        let timeout = openAfterTimeout(gate)
        let lookup = try await engine.resolve(for: key, codec: codec, options: .init(lookupPolicy: .cacheOnly)) {
            "should-not-run"
        }
        timeout.cancel()
        await gate.open()

        #expect(lookup.value == "old")
        #expect(try await refresh.value.value == "new")
        #expect(try await engine.peekMemory(for: key, codec: codec)?.value == "new")
    }
}

@Test func coreEngineMemoryLookupDuringStoreIsNotATypeMismatch() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let codec = UTF8StringCodec()

        // Many keys at once keep the memory store busy enough to interleave its calls.
        for batch in 0..<20 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<100 {
                    let key = coreKey("lookup-during-store-\(batch)-\(index)")
                    for caller in 0..<6 {
                        group.addTask {
                            if caller == 3 {
                                try await engine.store(
                                    "value",
                                    for: key,
                                    codec: codec,
                                    options: .init(writePolicy: .memoryOnly)
                                )
                            } else {
                                _ = try await engine.peekMemory(for: key, codec: codec)
                            }
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
    }
}

@Test func coreEngineMixedCacheOnlyLookupsKeepGenerationSingleFlight() async throws {
    try await withCoreEngine { engine, memory, storage, _ in
        let codec = UTF8StringCodec()

        for round in 0..<50 {
            let key = coreKey("mixed-lookups-\(round)")
            let counter = CallCounter()

            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<20 {
                    group.addTask {
                        if index.isMultiple(of: 2) {
                            let resolved = try await engine.resolve(for: key, codec: codec) {
                                await counter.increment()
                                return "generated"
                            }
                            #expect(resolved.value == "generated")
                        } else {
                            do {
                                let resolved = try await engine.resolve(
                                    for: key,
                                    codec: codec,
                                    options: .init(lookupPolicy: .cacheOnly)
                                ) {
                                    "should-not-run"
                                }
                                #expect(resolved.value == "generated")
                            } catch CacheCoreError.cacheMiss {
                            }
                        }
                    }
                }
                try await group.waitForAll()
            }

            let identity = CacheEntryIdentity(key: key, codec: codec)
            #expect(await counter.count == 1)
            #expect(await memory.containsValue(for: identity))
            #expect(try await storage.loadData(for: identity)?.data == Data("generated".utf8))
        }
    }
}

@Test func coreEngineSharesGeneratorFailureAndAllowsRegeneration() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("shared-failure")
        let codec = UTF8StringCodec()
        let counter = CallCounter()
        let gate = AsyncGate()

        let waiters = (0..<5).map { _ in
            Task {
                try await engine.resolve(for: key, codec: codec) {
                    await counter.increment()
                    await gate.wait()
                    throw CoreEngineTestError.generator
                }
            }
        }
        await counter.waitUntil(1)
        try await Task.sleep(nanoseconds: 50_000_000)
        await gate.open()

        for waiter in waiters {
            await #expect(throws: CoreEngineTestError.generator) {
                try await waiter.value
            }
        }
        #expect(await counter.count == 1)

        let regenerated = try await engine.resolve(for: key, codec: codec) {
            "regenerated"
        }
        #expect(regenerated.value == "regenerated")
    }
}

@Test func coreEngineSharedProducerFinishesAfterItsOnlyWaiterIsCancelled() async throws {
    try await withCoreEngine { engine, memory, storage, _ in
        let key = coreKey("share-cancelled-waiter")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()
        let gate = AsyncGate()

        let cancelled = Task {
            try await engine.resolve(for: key, codec: codec) {
                await counter.increment()
                await gate.wait()
                return "generated"
            }
        }
        await counter.waitUntil(1)
        cancelled.cancel()
        await expectCancellation(from: cancelled)

        async let joined = engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "should-not-run"
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        await gate.open()

        #expect(try await joined.value == "generated")
        #expect(await counter.count == 1)
        #expect(await memory.containsValue(for: identity))
        #expect(try await storage.loadData(for: identity) != nil)
    }
}

@Test(arguments: [false, true])
func coreEngineRemovalDuringGenerationKeepsGenerationSingleFlight(removesAll: Bool) async throws {
    try await withCoreEngine { engine, memory, storage, _ in
        let key = coreKey("remove-during-generation")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()
        let gate = AsyncGate()

        let first = Task {
            try await engine.resolve(for: key, codec: codec) {
                await counter.increment()
                await gate.wait()
                return "generated"
            }
        }
        await counter.waitUntil(1)
        if removesAll {
            try await engine.removeAll()
        } else {
            try await engine.remove(for: key, codec: codec)
        }

        async let second = engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "should-not-run"
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        await gate.open()

        #expect(try await first.value.value == "generated")
        #expect(try await second.value == "generated")
        #expect(await counter.count == 1)
        #expect(await memory.containsValue(for: identity))
        #expect(try await storage.loadData(for: identity) != nil)

        try await engine.remove(for: key, codec: codec)
        #expect(try await !engine.contains(for: key, codec: codec))
    }
}

@Test func coreEngineRefreshPolicyBypassesExistingCache() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("refresh")
        let codec = UTF8StringCodec()

        _ = try await engine.resolve(for: key, codec: codec) {
            "old"
        }

        let refreshed = try await engine.resolve(
            for: key,
            codec: codec,
            options: .init(lookupPolicy: .refresh)
        ) {
            "new"
        }
        let cachedAgain = try await engine.resolve(for: key, codec: codec) {
            "unused"
        }

        #expect(refreshed.value == "new")
        #expect(refreshed.source == .generated)
        #expect(cachedAgain.value == "new")
        #expect(cachedAgain.source == .memory)
    }
}

@Test func coreEngineMemoryOnlyWritePolicyDoesNotPersistToStorage() async throws {
    try await withCoreEngine { engine, _, _, rootDirectory in
        let key = coreKey("memory-only")
        let codec = UTF8StringCodec()

        let generated = try await engine.resolve(
            for: key,
            codec: codec,
            options: .init(writePolicy: .memoryOnly)
        ) {
            "memory"
        }
        let memoryHit = try await engine.resolve(for: key, codec: codec) {
            "unused"
        }

        let newEngine = CacheCoreEngine(
            memory: MemoryCacheStore(),
            storage: StorageCacheStore(rootDirectory: rootDirectory)
        )

        do {
            _ = try await newEngine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                "should-not-run"
            }
            Issue.record("Expected memory-only entry not to exist in storage.")
        } catch CacheCoreError.cacheMiss {
        }

        #expect(generated.source == .generated)
        #expect(memoryHit.value == "memory")
        #expect(memoryHit.source == .memory)
    }
}

@Test func coreEngineDisabledWritePolicyDoesNotEncodeOrCache() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("write-disabled")
        let codec = ThrowingEncodeStringCodec()

        let resolved = try await engine.resolve(
            for: key,
            codec: codec,
            options: .init(writePolicy: .disabled)
        ) {
            "transient"
        }

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                "should-not-run"
            }
            Issue.record("Expected disabled write policy not to cache value.")
        } catch CacheCoreError.cacheMiss {
        }

        #expect(resolved.value == "transient")
        #expect(resolved.source == .generated)
        #expect(resolved.metadata == nil)
    }
}

@Test func coreEnginePropagatesDecodeFailureFromStorageHit() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("decode-failure")
        let codec = ThrowingDecodeStringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()
        try await storage.store(Data("not-decodable".utf8), for: identity)

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(readFailurePolicy: .throwError)
            ) {
                await counter.increment()
                return "generated"
            }
            Issue.record("Expected decode error to be thrown.")
        } catch CoreEngineTestError.decode {
        }

        #expect(await counter.count == 0)
    }
}

@Test func coreEngineTreatsDecodeFailureAsMissByDefault() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("decode-failure-as-miss")
        let codec = ThrowingDecodeStringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()
        try await storage.store(Data("not-decodable".utf8), for: identity)

        let resolved = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "generated"
        }
        let storedAfterDecodeFailure = try await storage.loadData(for: identity)

        #expect(resolved.value == "generated")
        #expect(resolved.source == .generated)
        #expect(storedAfterDecodeFailure?.data == Data("generated".utf8))
        #expect(await counter.count == 1)
    }
}

@Test func coreEngineTreatsCorruptedStorageAsMissByDefault() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("corrupted-storage-as-miss")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let location = await storage.location(for: identity)
        let counter = CallCounter()

        try await storage.store(Data("old".utf8), for: identity)
        try Data("tampered".utf8).write(to: location.dataURL)

        let resolved = try await engine.resolve(for: key, codec: codec) {
            await counter.increment()
            return "new"
        }
        let stored = try await storage.loadData(for: identity)

        #expect(resolved.value == "new")
        #expect(resolved.source == .generated)
        #expect(stored?.data == Data("new".utf8))
        #expect(await counter.count == 1)
    }
}

@Test func coreEnginePropagatesCorruptedStorageWhenPolicyThrows() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("corrupted-storage-throws")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let location = await storage.location(for: identity)
        let counter = CallCounter()

        try await storage.store(Data("old".utf8), for: identity)
        try Data("tampered".utf8).write(to: location.dataURL)

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(readFailurePolicy: .throwError)
            ) {
                await counter.increment()
                return "new"
            }
            Issue.record("Expected corrupted storage to throw.")
        } catch StorageCacheStoreError.dataMismatch {
        }

        #expect(await counter.count == 0)
    }
}

@Test func coreEngineCacheOnlyTreatsCorruptedStorageAsMissWithoutGenerating() async throws {
    try await withCoreEngine { engine, _, storage, _ in
        let key = coreKey("cache-only-corruption")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let location = await storage.location(for: identity)
        let counter = CallCounter()

        try await storage.store(Data("old".utf8), for: identity)
        try Data("tampered".utf8).write(to: location.dataURL)

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                await counter.increment()
                return "new"
            }
            Issue.record("Expected cache-only corrupted storage to miss.")
        } catch CacheCoreError.cacheMiss {
        }

        let stored = try await storage.loadData(for: identity)

        #expect(stored == nil)
        #expect(await counter.count == 0)
    }
}

@Test func coreEnginePropagatesMemoryTypeMismatch() async throws {
    try await withCoreEngine { engine, memory, _, _ in
        let key = coreKey("memory-type-mismatch")
        let codec = UTF8StringCodec()
        let identity = CacheEntryIdentity(key: key, codec: codec)
        let counter = CallCounter()

        await memory.put(123, for: identity)

        do {
            _ = try await engine.resolve(for: key, codec: codec) {
                await counter.increment()
                return "generated"
            }
            Issue.record("Expected memory type mismatch to throw.")
        } catch CacheCoreError.valueTypeMismatch {
        }

        #expect(await counter.count == 0)
    }
}

@Test func coreEnginePropagatesEncodeFailureAndDoesNotCacheValue() async throws {
    try await withCoreEngine { engine, _, _, _ in
        let key = coreKey("encode-failure")
        let codec = ThrowingEncodeStringCodec()

        do {
            _ = try await engine.resolve(for: key, codec: codec) {
                "generated"
            }
            Issue.record("Expected encode error to be thrown.")
        } catch CoreEngineTestError.encode {
        }

        do {
            _ = try await engine.resolve(
                for: key,
                codec: codec,
                options: .init(lookupPolicy: .cacheOnly)
            ) {
                "should-not-run"
            }
            Issue.record("Expected encode failure not to cache value.")
        } catch CacheCoreError.cacheMiss {
        }
    }
}

/// These tests block a thread inside `decode`. Running them one at a time leaves
/// threads free to unblock it on machines with few cores.
@Suite(.serialized)
struct CoreEngineBlockedDecodeTests {
    @Test func coreEngineStorageReadDoesNotOverwriteNewerMemoryValue() async throws {
        try await withCoreEngine { engine, _, storage, _ in
            let key = coreKey("promotion-during-refresh")
            let decode = DecodeGate()
            let codec = GatedDecodeStringCodec(gate: decode)
            try await storage.store(Data("old".utf8), for: CacheEntryIdentity(key: key, codec: codec))

            let lookup = Task {
                try await engine.resolve(for: key, codec: codec, options: .init(lookupPolicy: .cacheOnly)) {
                    "should-not-run"
                }
            }
            while !decode.isWaiting {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            // A plain store overlaps a storage read the same way a refresh does.
            try await engine.store("new", for: key, codec: codec)
            decode.open()

            #expect(try await lookup.value.value == "old")
            #expect(try await engine.peekMemory(for: key, codec: codec)?.value == "new")
        }
    }

    @Test(arguments: [CacheSingleFlightPolicy.share, .cancelWhenNoWaiters])
    func coreEngineDecodeFailureRemovesOnlyTheEntryItRead(policy: CacheSingleFlightPolicy) async throws {
        try await withCoreEngine { engine, _, storage, _ in
            let key = coreKey("decode-failure-during-generation")
            let decode = DecodeGate()
            let codec = FirstDecodeGatedFailingCodec(gate: decode)
            let identity = CacheEntryIdentity(key: key, codec: codec)
            let lookupOptions = CacheCoreOptions(lookupPolicy: .cacheOnly, singleFlightPolicy: policy)
            try await storage.store(Data("undecodable".utf8), for: identity)

            let lookup = Task {
                try await engine.resolve(for: key, codec: codec, options: lookupOptions) {
                    "should-not-run"
                }
            }
            while !decode.isWaiting {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let generated = try await engine.resolve(for: key, codec: codec, options: .init(singleFlightPolicy: policy)) {
                "generated"
            }
            decode.open()

            await #expect(throws: CacheCoreError.cacheMiss) {
                try await lookup.value
            }
            #expect(generated.value == "generated")
            #expect(try await storage.loadData(for: identity)?.data == Data("generated".utf8))

            // Without a newer entry, the undecodable one is still removed.
            try await engine.removeAll()
            try await storage.store(Data("undecodable".utf8), for: identity)
            await #expect(throws: CacheCoreError.cacheMiss) {
                try await engine.resolve(for: key, codec: codec, options: lookupOptions) {
                    "should-not-run"
                }
            }
            #expect(try await storage.loadData(for: identity) == nil)
        }
    }
}

private struct UTF8StringCodec: CacheCodec {
    var identifier = "utf8-string-v1"

    func encode(_ value: String) throws -> Data {
        Data(value.utf8)
    }

    func decode(_ data: Data) throws -> String {
        String(decoding: data, as: UTF8.self)
    }
}

/// Fails to decode "undecodable", pausing only the first attempt.
private struct FirstDecodeGatedFailingCodec: CacheCodec {
    var identifier = "first-decode-gated-failing-v1"
    var gate: DecodeGate

    func encode(_ value: String) throws -> Data {
        Data(value.utf8)
    }

    func decode(_ data: Data) throws -> String {
        let value = String(decoding: data, as: UTF8.self)
        guard value == "undecodable" else {
            return value
        }
        if !gate.isWaiting {
            gate.wait()
        }
        throw CoreEngineTestError.decode
    }
}

private struct GatedDecodeStringCodec: CacheCodec {
    var identifier = "gated-decode-string-v1"
    var gate: DecodeGate

    func encode(_ value: String) throws -> Data {
        Data(value.utf8)
    }

    func decode(_ data: Data) throws -> String {
        gate.wait()
        return String(decoding: data, as: UTF8.self)
    }
}

/// `CacheCodec.decode` is synchronous, so pausing it needs a blocking gate.
private final class DecodeGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false
    private var hasWaiter = false

    var isWaiting: Bool {
        condition.withLock { hasWaiter }
    }

    func wait() {
        condition.withLock {
            hasWaiter = true
            while !isOpen {
                condition.wait()
            }
        }
    }

    func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }
}

private struct ThrowingEncodeStringCodec: CacheCodec {
    var identifier = "throwing-encode-string-v1"

    func encode(_ value: String) throws -> Data {
        throw CoreEngineTestError.encode
    }

    func decode(_ data: Data) throws -> String {
        String(decoding: data, as: UTF8.self)
    }
}

private struct ThrowingDecodeStringCodec: CacheCodec {
    var identifier = "throwing-decode-string-v1"

    func encode(_ value: String) throws -> Data {
        Data(value.utf8)
    }

    func decode(_ data: Data) throws -> String {
        throw CoreEngineTestError.decode
    }
}

private enum CoreEngineTestError: Error, Equatable {
    case generator
    case encode
    case decode
    case timeout
}

private actor CallCounter {
    private var value = 0
    private var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var count: Int {
        value
    }

    @discardableResult
    func increment() -> Int {
        value += 1
        resumeSatisfiedWaiters()
        return value
    }

    func waitUntil(_ target: Int) async {
        guard value < target else {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append((target: target, continuation: continuation))
        }
    }

    private func resumeSatisfiedWaiters() {
        var remaining: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in waiters {
            if value >= waiter.target {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else {
            return
        }

        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func open() {
        guard !isOpen else {
            return
        }

        isOpen = true
        let continuations = continuations
        self.continuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }
}

private actor CancellationProbe {
    private var observed = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func markObserved() {
        guard !observed else {
            return
        }

        observed = true
        let continuations = continuations
        self.continuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }

    func waitUntilObserved() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.wait()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                throw CoreEngineTestError.timeout
            }

            _ = try await group.next()
            group.cancelAll()
        }
    }

    private func wait() async {
        guard !observed else {
            return
        }

        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }
}

private func withCoreEngine<T>(
    now: Date = Date(timeIntervalSince1970: 1_800_000_200),
    _ operation: (CacheCoreEngine, MemoryCacheStore, StorageCacheStore, URL) async throws -> T
) async throws -> T {
    let rootDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "YashimaCoreEngineTests-\(UUID().uuidString)",
        isDirectory: true
    )
    let memory = MemoryCacheStore()
    let storage = StorageCacheStore(rootDirectory: rootDirectory, now: { now })
    let engine = CacheCoreEngine(memory: memory, storage: storage, now: { now })

    defer {
        try? FileManager.default.removeItem(at: rootDirectory)
    }

    return try await operation(engine, memory, storage, rootDirectory)
}

/// Keeps a lookup that wrongly waits for the generator from hanging the test.
private func openAfterTimeout(_ gate: AsyncGate) -> Task<Void, any Error> {
    Task {
        try await Task.sleep(nanoseconds: 2_000_000_000)
        await gate.open()
    }
}

private func coreKey(_ name: String) -> CacheKey {
    CacheKey(namespace: "core-engine-tests", identity: name)
}

private func expectCancellation<T>(
    from task: Task<T, any Error>
) async {
    do {
        _ = try await task.value
        Issue.record("Expected task to throw CancellationError.")
    } catch is CancellationError {
    } catch {
        Issue.record("Expected CancellationError, got \(error).")
    }
}

private func fileExists(at url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
}
