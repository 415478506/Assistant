import Foundation

/// 召回结果的后处理：按距离阈值过滤，并对同一题干去重。
/// 只处理排序好的候选，因此保留顺序，第一条即最相关。
enum RecallFilter {

    struct Outcome<Element> {
        let elements: [Element]
        let droppedByDistance: Int
        let droppedByDuplicate: Int
        /// 因距离被砍的候选里，距离最近的那条的数值；nil = 没有因距离被砍。
        let nearestDroppedDistance: Double?
    }

    static func apply<Element>(to elements: [Element],
                               maxDistance: Double,
                               distance: (Element) -> Double,
                               key: (Element) -> String?) -> Outcome<Element> {
        var seen = Set<String>()
        var kept: [Element] = []
        var droppedByDistance = 0
        var droppedByDuplicate = 0
        var nearestDropped: Double? = nil

        for element in elements {
            let value = distance(element)
            guard value <= maxDistance else {
                droppedByDistance += 1
                if nearestDropped == nil || value < nearestDropped! {
                    nearestDropped = value
                }
                continue
            }
            if let key = key(element), !key.isEmpty {
                let (inserted, _) = seen.insert(key)
                if !inserted {
                    droppedByDuplicate += 1
                    continue
                }
            }
            kept.append(element)
        }

        return Outcome(elements: kept,
                       droppedByDistance: droppedByDistance,
                       droppedByDuplicate: droppedByDuplicate,
                       nearestDroppedDistance: nearestDropped)
    }
}
