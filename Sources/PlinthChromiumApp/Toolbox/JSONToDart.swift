import Foundation

/// How JSON to Dart writes its classes. Kept between launches (Toolbox.swift).
struct DartOptions: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case plain, jsonSerializable, freezed
        var title: String {
            switch self {
            case .plain: "Plain Dart"
            case .jsonSerializable: "json_serializable"
            case .freezed: "Freezed"
            }
        }
    }
    enum Nullability: String, Codable, CaseIterable, Sendable {
        /// Nullable only where the JSON shows a value can be null or missing.
        case smart
        case allNullable
        case noneNullable
        var title: String {
            switch self {
            case .smart: "Where the JSON shows it"
            case .allNullable: "Every field"
            case .noneNullable: "No field"
            }
        }
    }
    enum Equality: String, Codable, CaseIterable, Sendable {
        case none, operators, equatable
        var title: String {
            switch self {
            case .none: "None"
            case .operators: "== and hashCode"
            case .equatable: "Equatable"
            }
        }
    }

    var rootName = "Model"
    var style: Style = .plain
    var nullability: Nullability = .smart
    var finalFields = true
    var constConstructor = true
    var fromJson = true
    var toJson = true
    var copyWith = false
    var toStringMethod = false
    var equality: Equality = .none
    /// Dart names in lowerCamelCase, mapped to the JSON's keys.
    var camelCase = true
    /// ISO 8601 text becomes DateTime.
    var dates = true
    /// num for every number, instead of int and double.
    var useNum = false
    /// Missing values become '' or 0 or false or [] instead of null.
    var defaults = false
    var sortFields = false
    /// Added to every class name, such as Model or Dto.
    var suffix = ""

    init() {}

    init(from decoder: Decoder) throws {
        // Options added later keep their defaults when an older file is read.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DartOptions()
        rootName = try c.decodeIfPresent(String.self, forKey: .rootName) ?? d.rootName
        style = try c.decodeIfPresent(Style.self, forKey: .style) ?? d.style
        nullability = try c.decodeIfPresent(Nullability.self, forKey: .nullability) ?? d.nullability
        finalFields = try c.decodeIfPresent(Bool.self, forKey: .finalFields) ?? d.finalFields
        constConstructor = try c.decodeIfPresent(Bool.self, forKey: .constConstructor) ?? d.constConstructor
        fromJson = try c.decodeIfPresent(Bool.self, forKey: .fromJson) ?? d.fromJson
        toJson = try c.decodeIfPresent(Bool.self, forKey: .toJson) ?? d.toJson
        copyWith = try c.decodeIfPresent(Bool.self, forKey: .copyWith) ?? d.copyWith
        toStringMethod = try c.decodeIfPresent(Bool.self, forKey: .toStringMethod) ?? d.toStringMethod
        equality = try c.decodeIfPresent(Equality.self, forKey: .equality) ?? d.equality
        camelCase = try c.decodeIfPresent(Bool.self, forKey: .camelCase) ?? d.camelCase
        dates = try c.decodeIfPresent(Bool.self, forKey: .dates) ?? d.dates
        useNum = try c.decodeIfPresent(Bool.self, forKey: .useNum) ?? d.useNum
        defaults = try c.decodeIfPresent(Bool.self, forKey: .defaults) ?? d.defaults
        sortFields = try c.decodeIfPresent(Bool.self, forKey: .sortFields) ?? d.sortFields
        suffix = try c.decodeIfPresent(String.self, forKey: .suffix) ?? d.suffix
    }
}

/// Writes Dart model classes for some JSON: one class per object shape, nested classes for nested objects,
/// lists typed by what they hold, and fromJson/toJson that match the JSON's own keys.
enum DartGenerator {
    struct Output: Equatable {
        var code: String
        var classNames: [String]
        /// The file the code belongs in (part directives need it), in snake_case.
        var fileName: String
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        case notJSON(JSONParseError)
        case notAnObject
        var description: String {
            switch self {
            case .notJSON(let e): e.description
            case .notAnObject: "The JSON needs an object, or a list of objects, at the top."
            }
        }
    }

    static func generate(_ text: String, _ options: DartOptions) -> Result<Output, Failure> {
        let json: OrderedJSON
        do { json = try OrderedJSON.parse(text) } catch let e as JSONParseError { return .failure(.notJSON(e)) } catch {
            return .failure(.notJSON(JSONParseError(message: "\(error)", line: 1, column: 1)))
        }
        return generate(json, options)
    }

    static func generate(_ json: OrderedJSON, _ options: DartOptions) -> Result<Output, Failure> {
        var builder = Builder(options: options)
        let rootName = builder.className(for: options.rootName.isEmpty ? "Model" : options.rootName, root: true)
        let isList: Bool
        switch json {
        case .object(let members):
            builder.define(rootName, samples: [members], parent: nil)
            isList = false
        case .array(let items):
            let objects = items.compactMap { item -> [OrderedJSON.Member]? in if case .object(let m) = item { m } else { nil } }
            guard !objects.isEmpty else { return .failure(.notAnObject) }
            builder.define(rootName, samples: objects, parent: nil)
            isList = true
        default:
            return .failure(.notAnObject)
        }
        let fileName = snakeCase(rootName)
        var writer = Writer(options: options, classes: builder.classes, fileName: fileName, rootIsList: isList, rootName: rootName)
        let code = writer.write()
        return .success(Output(code: code, classNames: builder.classes.map(\.name), fileName: fileName + ".dart"))
    }

    // MARK: The model

    indirect enum DartType: Equatable {
        case int, double, num, bool, string, dateTime, dynamic, map
        case object(String)
        case list(DartType, elementNullable: Bool)

        func name(nullable: Bool) -> String {
            let base: String
            switch self {
            case .int: base = "int"
            case .double: base = "double"
            case .num: base = "num"
            case .bool: base = "bool"
            case .string: base = "String"
            case .dateTime: base = "DateTime"
            case .dynamic: return "dynamic"
            case .map: base = "Map<String, dynamic>"
            case .object(let n): base = n
            case .list(let element, let elementNullable): base = "List<\(element.name(nullable: elementNullable))>"
            }
            return nullable ? base + "?" : base
        }

        /// Whether toJson must turn it into something else (an object, a date, or a list of those).
        var needsEncoding: Bool {
            switch self {
            case .object, .dateTime: true
            case .list(let e, _): e.needsEncoding
            default: false
            }
        }

        var isList: Bool { if case .list = self { true } else { false } }
    }

    struct Field: Equatable {
        var key: String
        var name: String
        var type: DartType
        var nullable: Bool
        /// A default for a missing value, as Dart (nil: none).
        var defaultValue: String?
    }

    struct DartClass: Equatable {
        var name: String
        var fields: [Field]
    }

    /// Works out the classes, naming them and sharing a class between identical shapes.
    private struct Builder {
        let options: DartOptions
        var classes: [DartClass] = []
        var taken: Set<String> = []

        init(options: DartOptions) { self.options = options }

        func className(for hint: String, root: Bool = false) -> String {
            var name = pascalCase(hint)
            if name.isEmpty { name = "Item" }
            if name.first?.isNumber == true { name = "N" + name }
            if dartReserved.contains(name) || dartTypeNames.contains(name) { name += root ? "" : "Data" }
            let suffix = pascalCase(options.suffix)
            if !suffix.isEmpty, !name.hasSuffix(suffix) { name += suffix }
            return name
        }

        /// Adds a class for these object samples (all the objects seen in that place), and returns its name.
        @discardableResult
        mutating func define(_ wanted: String, samples: [[OrderedJSON.Member]], parent: String?) -> String {
            // Keys in the order first seen across the samples.
            var keys: [String] = []
            var seen: Set<String> = []
            for sample in samples { for m in sample where !seen.contains(m.key) { seen.insert(m.key); keys.append(m.key) } }

            // Reserve the name before the nested classes, so the outer class keeps the plain name.
            var name = wanted
            if taken.contains(name) {
                let prefixed = parent.map { ($0.hasSuffix(pascalCase(options.suffix)) && !options.suffix.isEmpty
                    ? String($0.dropLast(pascalCase(options.suffix).count)) : $0) + name } ?? name
                name = taken.contains(prefixed) ? unique(prefixed) : prefixed
            }
            taken.insert(name)
            let index = classes.count
            classes.append(DartClass(name: name, fields: []))

            var fields: [Field] = []
            var usedNames: Set<String> = []
            for key in keys {
                let present = samples.compactMap { sample in sample.first(where: { $0.key == key })?.value }
                let missing = present.count < samples.count
                let values = present.filter { $0 != .null }
                let sawNull = values.count < present.count
                var type = infer(values, key: key, parent: name)
                var nullable: Bool
                switch options.nullability {
                case .smart: nullable = missing || sawNull || values.isEmpty
                case .allNullable: nullable = true
                case .noneNullable: nullable = false
                }
                if type == .dynamic { nullable = false }   // dynamic already takes null
                var defaultValue: String?
                if options.defaults, let d = defaultFor(type) {
                    defaultValue = d
                    nullable = false
                }
                if options.useNum, type == .int || type == .double { type = .num }
                var fieldName = options.camelCase ? lowerCamelCase(key) : sanitised(key)
                if fieldName.isEmpty { fieldName = "field" }
                if fieldName.first?.isNumber == true { fieldName = "n" + fieldName }
                if dartReserved.contains(fieldName) { fieldName += "Value" }
                var unique = fieldName, n = 2
                while usedNames.contains(unique) { unique = fieldName + "\(n)"; n += 1 }
                usedNames.insert(unique)
                fields.append(Field(key: key, name: unique, type: type, nullable: nullable, defaultValue: defaultValue))
            }
            if options.sortFields { fields.sort { $0.name.lowercased() < $1.name.lowercased() } }

            // A class just like one already written is that class.
            if let twin = classes.first(where: { $0.name != name && $0.fields == fields && !$0.fields.isEmpty }) {
                classes.remove(at: index)
                taken.remove(name)
                return twin.name
            }
            classes[index].fields = fields
            return name
        }

        mutating func infer(_ values: [OrderedJSON], key: String, parent: String) -> DartType {
            guard let first = values.first else { return .dynamic }
            switch first {
            case .bool:
                return values.allSatisfy { if case .bool = $0 { true } else { false } } ? .bool : .dynamic
            case .number:
                guard values.allSatisfy({ if case .number = $0 { true } else { false } }) else { return .dynamic }
                return values.allSatisfy(\.isWholeNumber) ? .int : .double
            case .string:
                let strings = values.compactMap { v -> String? in if case .string(let s) = v { s } else { nil } }
                guard strings.count == values.count else { return .dynamic }
                return options.dates && strings.allSatisfy(DartGenerator.looksLikeDate) ? .dateTime : .string
            case .object:
                let objects = values.compactMap { v -> [OrderedJSON.Member]? in if case .object(let m) = v { m } else { nil } }
                guard objects.count == values.count else { return .dynamic }
                if objects.allSatisfy(\.isEmpty) { return .map }
                return .object(define(className(for: key), samples: objects, parent: parent))
            case .array:
                let lists = values.compactMap { v -> [OrderedJSON]? in if case .array(let a) = v { a } else { nil } }
                guard lists.count == values.count else { return .dynamic }
                let elements = lists.flatMap { $0 }
                let nonNull = elements.filter { $0 != .null }
                let element = infer(nonNull, key: singular(key), parent: parent)
                return .list(element, elementNullable: nonNull.count < elements.count && element != .dynamic)
            case .null:
                return .dynamic
            }
        }

        func unique(_ name: String) -> String {
            var n = 2
            while taken.contains(name + "\(n)") { n += 1 }
            return name + "\(n)"
        }

        func defaultFor(_ type: DartType) -> String? {
            switch type {
            case .int, .num: "0"
            case .double: "0.0"
            case .bool: "false"
            case .string: "''"
            case .list: "const []"
            case .map: "const {}"
            default: nil
            }
        }
    }

    // MARK: Writing

    private struct Writer {
        let options: DartOptions
        let classes: [DartClass]
        let fileName: String
        let rootIsList: Bool
        let rootName: String
        var out: [String] = []

        init(options: DartOptions, classes: [DartClass], fileName: String, rootIsList: Bool, rootName: String) {
            self.options = options
            self.classes = classes
            self.fileName = fileName
            self.rootIsList = rootIsList
            self.rootName = rootName
        }

        var usesListEquality: Bool {
            options.style != .freezed && options.equality == .operators
                && classes.contains { $0.fields.contains { $0.type.isList || $0.type == .map } }
        }

        mutating func write() -> String {
            imports()
            if rootIsList {
                out.append("// The JSON is a list of \(rootName):")
                out.append("// final items = (jsonDecode(source) as List<dynamic>)")
                out.append("//     .map((e) => \(rootName).fromJson(e as Map<String, dynamic>))")
                out.append("//     .toList();")
                out.append("")
            }
            for (n, c) in classes.enumerated() {
                if n > 0 { out.append("") }
                switch options.style {
                case .plain, .jsonSerializable: writeClass(c)
                case .freezed: writeFreezed(c)
                }
            }
            return out.joined(separator: "\n") + "\n"
        }

        mutating func imports() {
            var lines: [String] = []
            switch options.style {
            case .plain: break
            case .jsonSerializable: lines.append("import 'package:json_annotation/json_annotation.dart';")
            case .freezed: lines.append("import 'package:freezed_annotation/freezed_annotation.dart';")
            }
            if options.style != .freezed, options.equality == .equatable { lines.append("import 'package:equatable/equatable.dart';") }
            if usesListEquality { lines.insert("import 'package:flutter/foundation.dart';", at: 0) }
            if !lines.isEmpty { out.append(contentsOf: lines.sorted()); out.append("") }
            switch options.style {
            case .plain: break
            case .jsonSerializable:
                out.append("part '\(fileName).g.dart';")
                out.append("")
            case .freezed:
                out.append("part '\(fileName).freezed.dart';")
                if options.fromJson || options.toJson { out.append("part '\(fileName).g.dart';") }
                out.append("")
            }
        }

        // Plain Dart and json_serializable: a class with fields and a constructor.
        mutating func writeClass(_ c: DartClass) {
            let generated = options.style == .jsonSerializable
            let isConst = options.constConstructor && options.finalFields
            if generated {
                var args = ["explicitToJson: true"]
                if !options.fromJson { args.append("createFactory: false") }
                if !options.toJson { args.append("createToJson: false") }
                out.append("@JsonSerializable(\(args.joined(separator: ", ")))")
            }
            let extends = options.equality == .equatable ? " extends Equatable" : ""
            out.append("class \(c.name)\(extends) {")
            for f in c.fields {
                if generated {
                    var args: [String] = []
                    if f.name != f.key { args.append("name: \(dartString(f.key))") }
                    if let d = f.defaultValue { args.append("defaultValue: \(d.replacingOccurrences(of: "const ", with: ""))") }
                    if !args.isEmpty { out.append("  @JsonKey(\(args.joined(separator: ", ")))") }
                }
                out.append("  \(options.finalFields ? "final " : "")\(f.type.name(nullable: f.nullable)) \(f.name);")
            }
            if !c.fields.isEmpty { out.append("") }

            // The constructor.
            if c.fields.isEmpty {
                out.append("  \(isConst ? "const " : "")\(c.name)();")
            } else {
                out.append("  \(isConst ? "const " : "")\(c.name)({")
                for f in c.fields {
                    out.append("    \(f.nullable || f.type == .dynamic ? "" : "required ")this.\(f.name),")
                }
                out.append("  });")
            }

            if options.fromJson {
                out.append("")
                if generated {
                    out.append("  factory \(c.name).fromJson(Map<String, dynamic> json) => _$\(c.name)FromJson(json);")
                } else if c.fields.isEmpty {
                    out.append("  factory \(c.name).fromJson(Map<String, dynamic> json) => \(isConst ? "const " : "")\(c.name)();")
                } else {
                    out.append("  factory \(c.name).fromJson(Map<String, dynamic> json) => \(c.name)(")
                    for f in c.fields {
                        out.append("        \(f.name): \(decode(f.type, nullable: f.nullable, default: f.defaultValue, "json[\(dartString(f.key))]", depth: 0)),")
                    }
                    out.append("      );")
                }
            }
            if options.toJson {
                out.append("")
                if generated {
                    out.append("  Map<String, dynamic> toJson() => _$\(c.name)ToJson(this);")
                } else {
                    out.append("  Map<String, dynamic> toJson() => {")
                    for f in c.fields {
                        out.append("        \(dartString(f.key)): \(encode(f.type, nullable: f.nullable, f.name, depth: 0)),")
                    }
                    out.append("      };")
                }
            }
            if options.copyWith { writeCopyWith(c) }
            if options.toStringMethod {
                out.append("")
                out.append("  @override")
                let parts = c.fields.map { "\($0.name): $\($0.name)" }.joined(separator: ", ")
                out.append("  String toString() => '\(c.name)(\(parts))';")
            }
            switch options.equality {
            case .none: break
            case .equatable:
                out.append("")
                out.append("  @override")
                out.append("  List<Object?> get props => [\(c.fields.map(\.name).joined(separator: ", "))];")
            case .operators:
                out.append("")
                out.append("  @override")
                out.append("  bool operator ==(Object other) =>")
                if c.fields.isEmpty {
                    out.append("      identical(this, other) || other is \(c.name);")
                } else {
                    out.append("      identical(this, other) ||")
                    let checks = c.fields.map { f -> String in
                        if f.type.isList { return "listEquals(other.\(f.name), \(f.name))" }
                        if f.type == .map { return "mapEquals(other.\(f.name), \(f.name))" }
                        return "other.\(f.name) == \(f.name)"
                    }
                    out.append("      other is \(c.name) &&")
                    for (n, check) in checks.enumerated() {
                        out.append("          \(check)\(n == checks.count - 1 ? ";" : " &&")")
                    }
                }
                out.append("")
                out.append("  @override")
                let hashed = c.fields.map { f in f.type.isList ? "Object.hashAll(\(f.name)\(f.nullable ? " ?? const []" : ""))" : f.name }
                out.append("  int get hashCode => Object.hashAll([\(hashed.joined(separator: ", "))]);")
            }
            out.append("}")
        }

        mutating func writeCopyWith(_ c: DartClass) {
            out.append("")
            if c.fields.isEmpty {
                out.append("  \(c.name) copyWith() => \(c.name)();")
                return
            }
            out.append("  \(c.name) copyWith({")
            for f in c.fields {
                let type = f.type == .dynamic ? "dynamic" : f.type.name(nullable: true)
                out.append("    \(type) \(f.name),")
            }
            out.append("  }) =>")
            out.append("      \(c.name)(")
            for f in c.fields { out.append("        \(f.name): \(f.name) ?? this.\(f.name),") }
            out.append("      );")
        }

        // Freezed writes the fields, copyWith, == and toString itself.
        mutating func writeFreezed(_ c: DartClass) {
            out.append("@freezed")
            out.append("abstract class \(c.name) with _$\(c.name) {")
            if c.fields.isEmpty {
                out.append("  const factory \(c.name)() = _\(c.name);")
            } else {
                out.append("  const factory \(c.name)({")
                for f in c.fields {
                    var line = "    "
                    if f.name != f.key { line += "@JsonKey(name: \(dartString(f.key))) " }
                    if let d = f.defaultValue { line += "@Default(\(d.replacingOccurrences(of: "const ", with: ""))) " }
                    else if !f.nullable && f.type != .dynamic { line += "required " }
                    line += "\(f.type.name(nullable: f.nullable)) \(f.name),"
                    out.append(line)
                }
                out.append("  }) = _\(c.name);")
            }
            if options.fromJson || options.toJson {
                out.append("")
                out.append("  factory \(c.name).fromJson(Map<String, dynamic> json) => _$\(c.name)FromJson(json);")
            }
            out.append("}")
        }

        /// Dart that reads `expr` (a value from the decoded JSON) as `type`.
        func decode(_ type: DartType, nullable: Bool, default def: String?, _ expr: String, depth: Int) -> String {
            let fallback = def.map { " ?? \($0)" } ?? ""
            let optional = nullable || def != nil
            let e = depth == 0 ? "e" : "e\(depth + 1)"
            switch type {
            case .int, .num, .bool, .string:
                let name = type.name(nullable: false)
                return optional ? "\(expr) as \(name)?\(fallback)" : "\(expr) as \(name)"
            case .double:
                return optional ? "(\(expr) as num?)?.toDouble()\(fallback)" : "(\(expr) as num).toDouble()"
            case .dynamic:
                return expr
            case .map:
                return optional ? "\(expr) as Map<String, dynamic>?\(fallback)" : "\(expr) as Map<String, dynamic>"
            case .dateTime:
                return optional ? "\(expr) == null ? null : DateTime.parse(\(expr) as String)" : "DateTime.parse(\(expr) as String)"
            case .object(let name):
                return optional ? "\(expr) == null ? null : \(name).fromJson(\(expr) as Map<String, dynamic>)"
                    : "\(name).fromJson(\(expr) as Map<String, dynamic>)"
            case .list(let element, let elementNullable):
                let inner = decode(element, nullable: elementNullable, default: nil, e, depth: depth + 1)
                let mapped = inner == e ? "" : ".map((\(e)) => \(inner))"
                if optional {
                    return mapped.isEmpty ? "(\(expr) as List<dynamic>?)?.toList()\(fallback)"
                        : "(\(expr) as List<dynamic>?)?\(mapped).toList()\(fallback)"
                }
                return "(\(expr) as List<dynamic>)\(mapped).toList()"
            }
        }

        /// Dart that turns the field `expr` back into JSON.
        func encode(_ type: DartType, nullable: Bool, _ expr: String, depth: Int) -> String {
            let q = nullable ? "?" : ""
            let e = depth == 0 ? "e" : "e\(depth + 1)"
            switch type {
            case .dateTime: return "\(expr)\(q).toIso8601String()"
            case .object: return "\(expr)\(q).toJson()"
            case .list(let element, let elementNullable) where element.needsEncoding:
                return "\(expr)\(q).map((\(e)) => \(encode(element, nullable: elementNullable, e, depth: depth + 1))).toList()"
            default: return expr
            }
        }
    }

    // MARK: Names

    static func pascalCase(_ text: String) -> String {
        words(text).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    static func lowerCamelCase(_ text: String) -> String {
        let w = words(text)
        guard let first = w.first else { return "" }
        // An all-capitals key (ID, URL) reads as one lower-case word.
        let head = first == first.uppercased() ? first.lowercased() : first.prefix(1).lowercased() + first.dropFirst()
        return head + w.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    static func snakeCase(_ text: String) -> String {
        words(text).map { $0.lowercased() }.joined(separator: "_")
    }

    /// Splits a key into words at anything that isn't a letter or digit, and where a lower-case letter meets
    /// a capital (firstName, HTTPServer).
    static func words(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            guard c.isLetter || c.isNumber, c.isASCII || c.isLetter else {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if let last = current.last, c.isUppercase {
                let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                if last.isLowercase || last.isNumber || (last.isUppercase && nextIsLower) {
                    words.append(current)
                    current = ""
                }
            }
            current.append(c)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    static func sanitised(_ key: String) -> String {
        String(key.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
    }

    /// "categories" → "category", "addresses" → "address", "items" → "item"; a word without a plural
    /// ending gets "Item".
    static func singular(_ key: String) -> String {
        let lower = key.lowercased()
        if lower.hasSuffix("ies"), key.count > 3 { return String(key.dropLast(3)) + "y" }
        for ending in ["sses", "shes", "ches", "xes", "zes"] where lower.hasSuffix(ending) { return String(key.dropLast(2)) }
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), key.count > 1 { return String(key.dropLast()) }
        return key + "Item"
    }

    static func dartString(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "$", with: "\\$") + "'"
    }

    /// ISO 8601 dates and date-times: 2024-05-01, 2024-05-01T10:00:00Z, 2024-05-01 10:00:00.123+02:00.
    static func looksLikeDate(_ text: String) -> Bool {
        text.range(of: #"^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?$"#, options: .regularExpression) != nil
    }

    static let dartReserved: Set<String> = [
        "abstract", "as", "assert", "async", "await", "base", "break", "case", "catch", "class", "const", "continue", "covariant",
        "default", "deferred", "do", "dynamic", "else", "enum", "export", "extends", "extension", "external", "factory", "false",
        "final", "finally", "for", "Function", "get", "hide", "if", "implements", "import", "in", "interface", "is", "late",
        "library", "mixin", "new", "null", "of", "on", "operator", "part", "required", "rethrow", "return", "sealed", "set",
        "show", "static", "super", "switch", "sync", "this", "throw", "true", "try", "type", "typedef", "var", "void", "when",
        "while", "with", "yield", "hashCode", "runtimeType", "toString", "noSuchMethod", "props", "copyWith", "toJson",
    ]

    /// Class names that would hide Dart's own.
    static let dartTypeNames: Set<String> = [
        "List", "Map", "Set", "String", "Object", "Type", "Function", "Iterable", "Future", "Stream", "DateTime", "Duration",
        "Error", "Exception", "Symbol", "Null", "Record", "Enum", "Uri",
    ]
}
