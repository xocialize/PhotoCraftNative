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
            var result: T?
            // The thread is joined before this returns, and the box is released here, so nothing
            // holds the closure afterwards (a `Thread` keeps its block until some time after it
            // signals, which trips the non-escaping check now and then).
            let box = Box { result = body() }
            var attr = pthread_attr_t()
            pthread_attr_init(&attr)
            pthread_attr_setstacksize(&attr, stackSize)
            defer { pthread_attr_destroy(&attr) }
            var thread: pthread_t?
            let started = pthread_create(&thread, &attr, { ctx in
                Unmanaged<Box>.fromOpaque(ctx).takeUnretainedValue().work()
                return nil
            }, Unmanaged.passUnretained(box).toOpaque())
            if started == 0, let thread {
                pthread_join(thread, nil)
            } else {
                // No thread to be had: the caller's stack is all there is.
                box.work()
            }
            return withExtendedLifetime(box) { result! }
        }
    }

    private final class Box {
        let work: () -> Void
        init(_ work: @escaping () -> Void) { self.work = work }
    }
}
