// Generated using the ObjectBox Swift Generator — https://objectbox.io
// DO NOT EDIT

// swiftlint:disable all
import ObjectBox
import Foundation

// MARK: - Entity metadata

extension QuestionVector: ObjectBox.Entity {}

extension QuestionVector: ObjectBox.__EntityRelatable {
    internal typealias EntityType = QuestionVector

    internal var _id: EntityId<QuestionVector> {
        return EntityId<QuestionVector>(self.id.value)
    }
}

extension QuestionVector: ObjectBox.EntityInspectable {
    internal typealias EntityBindingType = QuestionVectorBinding

    /// Generated metadata used by ObjectBox to persist the entity.
    internal static let entityInfo = ObjectBox.EntityInfo(name: "QuestionVector", id: 1)

    internal static let entityBinding = EntityBindingType()

    fileprivate static func buildEntity(modelBuilder: ObjectBox.ModelBuilder) throws {
        let entityBuilder = try modelBuilder.entityBuilder(for: QuestionVector.self, id: 1, uid: 552723902290928640)
        try entityBuilder.addProperty(name: "id", type: PropertyType.long, flags: [.id], id: 1, uid: 5846050537440169472)
        try entityBuilder.addProperty(name: "questionID", type: PropertyType.long, id: 2, uid: 6875471089417812224)
        try entityBuilder.addProperty(name: "type", type: PropertyType.long, id: 3, uid: 3493147853801517312)
        try entityBuilder.addProperty(name: "subjectID", type: PropertyType.long, id: 4, uid: 4685920656106160896)
        try entityBuilder.addProperty(name: "section", type: PropertyType.long, id: 5, uid: 760323265358354432)
        try entityBuilder.addProperty(name: "pointID", type: PropertyType.string, id: 6, uid: 8659191822982578176)
        try entityBuilder.addProperty(name: "modelIdentifier", type: PropertyType.string, id: 7, uid: 8982575711644451072)
        try entityBuilder.addProperty(name: "revision", type: PropertyType.long, id: 8, uid: 7906443174980587776)
        try entityBuilder.addProperty(name: "algorithm", type: PropertyType.string, id: 9, uid: 8828316456677232896)
        try entityBuilder.addProperty(name: "members", type: PropertyType.string, id: 12, uid: 7322126685937675264)
        try entityBuilder.addProperty(name: "vector", type: PropertyType.floatVector, flags: [.indexed], id: 10, uid: 8028758021276111616, indexId: 1, indexUid: 4932016452430462208)
            .hnswParams(dimensions: 512, neighborsPerNode: nil, indexingSearchCount: nil, flags: nil, distanceType: HnswDistanceType.cosine, reparationBacklinkProbability: nil, vectorCacheHintSizeKB: nil)

        try entityBuilder.lastProperty(id: 12, uid: 7322126685937675264)
    }
}

extension QuestionVector {
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.id == myId }
    internal static var id: Property<QuestionVector, Id, Id> { return Property<QuestionVector, Id, Id>(propertyId: 1, isPrimaryKey: true) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.questionID > 1234 }
    internal static var questionID: Property<QuestionVector, Int64, Void> { return Property<QuestionVector, Int64, Void>(propertyId: 2, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.type > 1234 }
    internal static var type: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 3, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.subjectID > 1234 }
    internal static var subjectID: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 4, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.section > 1234 }
    internal static var section: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 5, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.pointID.startsWith("X") }
    internal static var pointID: Property<QuestionVector, String?, Void> { return Property<QuestionVector, String?, Void>(propertyId: 6, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.modelIdentifier.startsWith("X") }
    internal static var modelIdentifier: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 7, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.revision > 1234 }
    internal static var revision: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 8, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.algorithm.startsWith("X") }
    internal static var algorithm: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 9, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.members.startsWith("X") }
    internal static var members: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 12, isPrimaryKey: false) }
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { QuestionVector.vector.isGreaterThan(value) }
    internal static var vector: Property<QuestionVector, HnswIndexPropertyType, Void> { return Property<QuestionVector, HnswIndexPropertyType, Void>(propertyId: 10, isPrimaryKey: false) }

    fileprivate func __setId(identifier: ObjectBox.Id) {
        self.id = Id(identifier)
    }
}

extension ObjectBox.Property where E == QuestionVector {
    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .id == myId }

    internal static var id: Property<QuestionVector, Id, Id> { return Property<QuestionVector, Id, Id>(propertyId: 1, isPrimaryKey: true) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .questionID > 1234 }

    internal static var questionID: Property<QuestionVector, Int64, Void> { return Property<QuestionVector, Int64, Void>(propertyId: 2, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .type > 1234 }

    internal static var type: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 3, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .subjectID > 1234 }

    internal static var subjectID: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 4, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .section > 1234 }

    internal static var section: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 5, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .pointID.startsWith("X") }

    internal static var pointID: Property<QuestionVector, String?, Void> { return Property<QuestionVector, String?, Void>(propertyId: 6, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .modelIdentifier.startsWith("X") }

    internal static var modelIdentifier: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 7, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .revision > 1234 }

    internal static var revision: Property<QuestionVector, Int, Void> { return Property<QuestionVector, Int, Void>(propertyId: 8, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .algorithm.startsWith("X") }

    internal static var algorithm: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 9, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .members.startsWith("X") }

    internal static var members: Property<QuestionVector, String, Void> { return Property<QuestionVector, String, Void>(propertyId: 12, isPrimaryKey: false) }

    /// Generated entity property information.
    ///
    /// You may want to use this in queries to specify fetch conditions, for example:
    ///
    ///     box.query { .vector.isNotNil() }

    internal static var vector: Property<QuestionVector, HnswIndexPropertyType, Void> { return Property<QuestionVector, HnswIndexPropertyType, Void>(propertyId: 10, isPrimaryKey: false) }

}


/// Generated service type to handle persisting and reading entity data. Exposed through `QuestionVector.EntityBindingType`.
internal final class QuestionVectorBinding: ObjectBox.EntityBinding, Sendable {
    internal typealias EntityType = QuestionVector
    internal typealias IdType = Id

    internal required init() {}

    internal func generatorBindingVersion() -> Int { 1 }

    internal func setEntityIdUnlessStruct(of entity: EntityType, to entityId: ObjectBox.Id) {
        entity.__setId(identifier: entityId)
    }

    internal func entityId(of entity: EntityType) -> ObjectBox.Id {
        return entity.id.value
    }

    internal func collect(fromEntity entity: EntityType, id: ObjectBox.Id,
                                  propertyCollector: ObjectBox.FlatBufferBuilder, store: ObjectBox.Store) throws {
        let propertyOffset_pointID = propertyCollector.prepare(string: entity.pointID)
        let propertyOffset_modelIdentifier = propertyCollector.prepare(string: entity.modelIdentifier)
        let propertyOffset_algorithm = propertyCollector.prepare(string: entity.algorithm)
        let propertyOffset_members = propertyCollector.prepare(string: entity.members)
        let propertyOffset_vector = propertyCollector.prepare(values: entity.vector)

        propertyCollector.collect(id, at: 2 + 2 * 1)
        propertyCollector.collect(entity.questionID, at: 2 + 2 * 2)
        propertyCollector.collect(entity.type, at: 2 + 2 * 3)
        propertyCollector.collect(entity.subjectID, at: 2 + 2 * 4)
        propertyCollector.collect(entity.section, at: 2 + 2 * 5)
        propertyCollector.collect(entity.revision, at: 2 + 2 * 8)
        propertyCollector.collect(dataOffset: propertyOffset_pointID, at: 2 + 2 * 6)
        propertyCollector.collect(dataOffset: propertyOffset_modelIdentifier, at: 2 + 2 * 7)
        propertyCollector.collect(dataOffset: propertyOffset_algorithm, at: 2 + 2 * 9)
        propertyCollector.collect(dataOffset: propertyOffset_members, at: 2 + 2 * 12)
        propertyCollector.collect(dataOffset: propertyOffset_vector, at: 2 + 2 * 10)
    }

    internal func createEntity(entityReader: ObjectBox.FlatBufferReader, store: ObjectBox.Store) -> EntityType {
        let entity = QuestionVector()

        entity.id = entityReader.read(at: 2 + 2 * 1)
        entity.questionID = entityReader.read(at: 2 + 2 * 2)
        entity.type = entityReader.read(at: 2 + 2 * 3)
        entity.subjectID = entityReader.read(at: 2 + 2 * 4)
        entity.section = entityReader.read(at: 2 + 2 * 5)
        entity.pointID = entityReader.read(at: 2 + 2 * 6)
        entity.modelIdentifier = entityReader.read(at: 2 + 2 * 7)
        entity.revision = entityReader.read(at: 2 + 2 * 8)
        entity.algorithm = entityReader.read(at: 2 + 2 * 9)
        entity.members = entityReader.read(at: 2 + 2 * 12)
        entity.vector = entityReader.read(at: 2 + 2 * 10)

        return entity
    }
}


/// Helper function that allows calling Enum(rawValue: value) with a nil value, which will return nil.
fileprivate func optConstruct<T: RawRepresentable>(_ type: T.Type, rawValue: T.RawValue?) -> T? {
    guard let rawValue = rawValue else { return nil }
    return T(rawValue: rawValue)
}

// MARK: - Store setup

fileprivate func cModel() throws -> OpaquePointer {
    let modelBuilder = try ObjectBox.ModelBuilder()
    try QuestionVector.buildEntity(modelBuilder: modelBuilder)
    modelBuilder.lastEntity(id: 1, uid: 552723902290928640)
    modelBuilder.lastIndex(id: 1, uid: 4932016452430462208)
    return modelBuilder.finish()
}

extension ObjectBox.Store {
    /// A store with a fully configured model. Created by the code generator with your model's metadata in place.
    ///
    /// # In-memory database
    /// To use a file-less in-memory database, instead of a directory path pass `memory:` 
    /// together with an identifier string:
    /// ```swift
    /// let inMemoryStore = try Store(directoryPath: "memory:test-db")
    /// ```
    ///
    /// - Parameters:
    ///   - directoryPath: The directory path in which ObjectBox places its database files for this store,
    ///     or to use an in-memory database `memory:<identifier>`.
    ///   - maxDbSizeInKByte: Limit of on-disk space for the database files. Default is `1024 * 1024` (1 GiB).
    ///   - fileMode: UNIX-style bit mask used for the database files; default is `0o644`.
    ///     Note: directories become searchable if the "read" or "write" permission is set (e.g. 0640 becomes 0750).
    ///   - maxReaders: The maximum number of readers.
    ///     "Readers" are a finite resource for which we need to define a maximum number upfront.
    ///     The default value is enough for most apps and usually you can ignore it completely.
    ///     However, if you get the maxReadersExceeded error, you should verify your
    ///     threading. For each thread, ObjectBox uses multiple readers. Their number (per thread) depends
    ///     on number of types, relations, and usage patterns. Thus, if you are working with many threads
    ///     (e.g. in a server-like scenario), it can make sense to increase the maximum number of readers.
    ///     Note: The internal default is currently around 120. So when hitting this limit, try values around 200-500.
    ///   - readOnly: Opens the database in read-only mode, i.e. not allowing write transactions.
    ///
    /// - important: This initializer is created by the code generator. If you only see the internal `init(model:...)`
    ///              initializer, trigger code generation by building your project.
    internal convenience init(directoryPath: String, maxDbSizeInKByte: UInt64 = 1024 * 1024,
                            fileMode: UInt32 = 0o644, maxReaders: UInt32 = 0, readOnly: Bool = false) throws {
        try self.init(
            model: try cModel(),
            directory: directoryPath,
            maxDbSizeInKByte: maxDbSizeInKByte,
            fileMode: fileMode,
            maxReaders: maxReaders,
            readOnly: readOnly)
    }
}

// swiftlint:enable all
