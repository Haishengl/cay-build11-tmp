







import Foundation



public protocol QueryParserCache: AnyObject, Sendable {

    
    func get(_ query: String) -> Evaluator?

    
    
    
    
    
    func set(_ query: String, _ evaluator: Evaluator)

}


public extension QueryParser {

    
    enum CacheLimit: Sendable {
        
        
        
        
        
        
        
        
        case count(Int)

        
        
        case unlimited
    }


    
    final class DefaultCache: QueryParserCache {
        
        private static let defaultCountLimit = 300

        
        public convenience init () {
            self.init(limit: .count(Self.defaultCountLimit))
        }

        
        private let cache: SoupLRUCache<String, Evaluator>
        private let cacheLock = Mutex()

        
        public init (limit: CacheLimit) {
            switch limit {
            case .count(let count):
                assert(count > 0, "Cache count must be greater than 0")
                if count > 0 {
                    cache = SoupLRUCache(countLimit: count)
                } else {
                    cache = SoupLRUCache(countLimit: Self.defaultCountLimit)
                }
            case .unlimited:
                cache = SoupLRUCache(countLimit: .max)
            }
        }

        public func get(_ query: String) -> Evaluator? {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return cache.value(forKey: query)
        }

        public func set(_ query: String, _ evaluator: Evaluator) {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            cache.setValue(evaluator, forKey: query)
        }
    }

}
