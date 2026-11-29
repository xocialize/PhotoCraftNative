// Running deeply recursive work where it has room.

import Foundation

/// Work that recurses once per group level runs on a thread with a large stack when the document
/// nests deeply: queue and task threads have 512 KiB, which a tree walk holding layers by value
/// exhausts long before the 100 levels a document may nest.
enum DeepStack {
    /// Nesting up to which the caller's own stack is used.
    static let inlineDepth = 8
    /// The stack of the thread deeper work runs on.
    static let stackSize = 64 << 20

    /// Runs `body` and returns its result: inline for a shallow tree, else on a large-stack thread
    /// the caller waits for.
    static func run<T>(depth: Int, _ body: () -> T) -> T {
        if depth <= inlineDepth { return body() }
        return withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) var result: T?
            nonisolated(unsafe) let work = body
            let done = DispatchSemaphore(value: 0)
            let thread = Thread {
                result = work()
                done.signal()
            }
            thread.stackSize = stackSize
            thread.start()
            done.wait()
            return result!
        }
    }
}
