import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct OrderedJSONTests {
    @Test func keepsTheKeysInTheirOrder() throws {
        let json = try OrderedJSON.parse(#"{"z": 1, "a": [true, null, "x"], "m": {"k": 2.50}}"#)
        guard case .object(let members) = json else { Issue.record("not an object"); return }
        #expect(members.map(\.key) == ["z", "a", "m"])
        // Numbers keep how they were written.
        #expect(json.text(indent: 0) == #"{"z":1,"a":[true,null,"x"],"m":{"k":2.50}}"#)
    }

    @Test func printsWithIndentation() throws {
        let json = try OrderedJSON.parse(#"{"a":[1,2],"b":{}}"#)
        #expect(json.text() == "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {}\n}")
    }

    @Test func readsCommentsAndEscapes() throws {
        let json = try OrderedJSON.parse("""
        // A comment, as JSON with comments has
        {"name": "Ada \\"the first\\"", /* inline */ "emoji": "\\ud83d\\ude00", "tab": "a\\tb"}
        """)
        guard case .object(let members) = json else { Issue.record("not an object"); return }
        #expect(members[0].value == .string("Ada \"the first\""))
        #expect(members[1].value == .string("😀"))
        #expect(OrderedJSON.quoted("a\tb\"") == #""a\tb\"""#)
    }

    @Test func saysWhereItFailed() {
        #expect(throws: JSONParseError.self) { try OrderedJSON.parse("{\n  \"a\": 1,\n  \"b\" 2\n}") }
        do {
            _ = try OrderedJSON.parse("{\n  \"a\": 1,\n  \"b\" 2\n}")
        } catch let error as JSONParseError {
            #expect(error.line == 3)
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(throws: JSONParseError.self) { try OrderedJSON.parse("[1, 2") }
        #expect(throws: JSONParseError.self) { try OrderedJSON.parse("{} extra") }
    }

    @Test func wholeNumbersAreTold() throws {
        #expect(try OrderedJSON.parse("3").isWholeNumber)
        #expect(try OrderedJSON.parse("-12").isWholeNumber)
        #expect(try OrderedJSON.parse("3.5").isWholeNumber == false)
    }
}

@Suite struct JSONToDartTests {
    static let user = #"""
    {"id": 1, "full_name": "Ada", "score": 9.5, "created_at": "2024-05-01T10:00:00Z", "tags": ["a"],
     "address": {"city": "Cairo", "zip": null}, "friends": [{"id": 2, "name": "B"}, {"id": 3}], "class": true}
    """#

    func generate(_ json: String = user, _ change: (inout DartOptions) -> Void = { _ in }) throws -> DartGenerator.Output {
        var options = DartOptions()
        options.rootName = "User"
        change(&options)
        return try DartGenerator.generate(json, options).get()
    }

    @Test func plainClassesWithFromJsonAndToJson() throws {
        let out = try generate()
        #expect(out.classNames == ["User", "Address", "Friend"])
        #expect(out.fileName == "user.dart")
        let code = out.code
        #expect(code.contains("class User {"))
        #expect(code.contains("  final int id;"))
        #expect(code.contains("  final String fullName;"))
        #expect(code.contains("  final double score;"))
        #expect(code.contains("  final DateTime createdAt;"))
        #expect(code.contains("  final List<String> tags;"))
        #expect(code.contains("  final List<Friend> friends;"))
        // A Dart keyword as a key gets a name of its own, mapped back to the key.
        #expect(code.contains("  final bool classValue;"))
        #expect(code.contains("classValue: json['class'] as bool,"))
        #expect(code.contains("'class': classValue,"))
        #expect(code.contains("fullName: json['full_name'] as String,"))
        #expect(code.contains("score: (json['score'] as num).toDouble(),"))
        #expect(code.contains("createdAt: DateTime.parse(json['created_at'] as String),"))
        #expect(code.contains("'created_at': createdAt.toIso8601String(),"))
        #expect(code.contains("friends: (json['friends'] as List<dynamic>).map((e) => Friend.fromJson(e as Map<String, dynamic>)).toList(),"))
        #expect(code.contains("const User({"))
    }

    @Test func nullableOnlyWhereTheJSONShowsIt() throws {
        let code = try generate().code
        // "name" is missing from one friend; "zip" was only ever null.
        #expect(code.contains("  final String? name;"))
        #expect(code.contains("    this.name,"))
        #expect(code.contains("  final dynamic zip;"))
        #expect(code.contains("  final int id;"))

        let all = try generate { $0.nullability = .allNullable }.code
        #expect(all.contains("  final int? id;"))
        let none = try generate { $0.nullability = .noneNullable }.code
        #expect(none.contains("  final String name;"))
    }

    @Test func optionsChangeTheFields() throws {
        let snake = try generate { $0.camelCase = false }.code
        #expect(snake.contains("  final String full_name;"))
        let notFinal = try generate { $0.finalFields = false; $0.constConstructor = false }.code
        #expect(notFinal.contains("  int id;"))
        #expect(!notFinal.contains("const User("))
        let noDates = try generate { $0.dates = false }.code
        #expect(noDates.contains("  final String createdAt;"))
        let nums = try generate { $0.useNum = true }.code
        #expect(nums.contains("  final num id;") && nums.contains("  final num score;"))
        let sorted = try generate { $0.sortFields = true }.code
        let order = ["address", "classValue", "createdAt", "friends", "fullName", "id", "score", "tags"]
            .compactMap { sorted.range(of: " \($0);")?.lowerBound }
        #expect(order == order.sorted())
        let suffixed = try generate { $0.suffix = "Dto" }
        #expect(suffixed.classNames == ["UserDto", "AddressDto", "FriendDto"])
        let defaults = try generate { $0.defaults = true }.code
        // A missing value becomes '' instead of null.
        #expect(defaults.contains("  final String name;"))
        #expect(defaults.contains("name: json['name'] as String? ?? '',"))
    }

    @Test func extrasCanBeAdded() throws {
        let code = try generate { $0.copyWith = true; $0.toStringMethod = true; $0.equality = .operators }.code
        #expect(code.contains("User copyWith({"))
        #expect(code.contains("id: id ?? this.id,"))
        #expect(code.contains("String toString() => 'User(id: $id,"))
        #expect(code.contains("bool operator ==(Object other) =>"))
        #expect(code.contains("listEquals(other.tags, tags)"))
        #expect(code.contains("int get hashCode"))
        #expect(code.contains("import 'package:flutter/foundation.dart';"))

        let equatable = try generate { $0.equality = .equatable }.code
        #expect(equatable.contains("extends Equatable"))
        #expect(equatable.contains("List<Object?> get props"))

        let bare = try generate { $0.fromJson = false; $0.toJson = false }.code
        #expect(!bare.contains("fromJson") && !bare.contains("toJson"))
    }

    @Test func freezedAndJsonSerializable() throws {
        let freezed = try generate { $0.style = .freezed }.code
        #expect(freezed.contains("part 'user.freezed.dart';"))
        #expect(freezed.contains("part 'user.g.dart';"))
        #expect(freezed.contains("@freezed"))
        #expect(freezed.contains("@JsonKey(name: 'full_name') required String fullName,"))
        #expect(freezed.contains("}) = _User;"))
        #expect(freezed.contains("factory User.fromJson(Map<String, dynamic> json) => _$UserFromJson(json);"))

        let serializable = try generate { $0.style = .jsonSerializable }.code
        #expect(serializable.contains("@JsonSerializable(explicitToJson: true)"))
        #expect(serializable.contains("part 'user.g.dart';"))
        #expect(serializable.contains("  @JsonKey(name: 'full_name')\n  final String fullName;"))
        #expect(serializable.contains("Map<String, dynamic> toJson() => _$UserToJson(this);"))
    }

    @Test func aListAtTheTopMergesItsObjects() throws {
        let out = try generate(#"[{"id": 1}, {"id": 2, "note": "x"}]"#)
        #expect(out.classNames == ["User"])
        #expect(out.code.contains("  final String? note;"))
        #expect(out.code.contains("  final int id;"))
    }

    @Test func sameShapesShareAClassAndNamesDontClash() throws {
        let out = try generate(#"{"home": {"city": "A"}, "work": {"city": "B"}, "user": {"user": {"x": 1}}}"#)
        // home and work look alike: one class serves both.
        #expect(out.classNames.contains("Home"))
        #expect(!out.classNames.contains("Work"))
        #expect(out.code.contains("  final Home work;"))
        // A nested class named like its outer one gets the outer name in front.
        #expect(Set(out.classNames).count == out.classNames.count)
    }

    @Test func numbersMixedAreDoubles() throws {
        let code = try generate(#"{"values": [1, 2.5], "n": [1, 2], "mixed": [1, "a"], "empty": []}"#).code
        #expect(code.contains("  final List<double> values;"))
        #expect(code.contains("  final List<int> n;"))
        #expect(code.contains("  final List<dynamic> mixed;"))
        #expect(code.contains("  final List<dynamic> empty;"))
    }

    @Test func badInputSaysWhy() {
        var options = DartOptions()
        options.rootName = "X"
        #expect(throws: DartGenerator.Failure.self) { try DartGenerator.generate("[1, 2]", options).get() }
        #expect(throws: DartGenerator.Failure.self) { try DartGenerator.generate("\"text\"", options).get() }
        #expect(throws: DartGenerator.Failure.self) { try DartGenerator.generate("{oops}", options).get() }
        #expect(DartGenerator.Failure.notAnObject.description.contains("object"))
    }

    @Test func optionsFromAnOlderFileKeepTheirDefaults() throws {
        let options = try JSONDecoder().decode(DartOptions.self, from: Data(#"{"rootName": "Old", "style": "freezed"}"#.utf8))
        #expect(options.rootName == "Old")
        #expect(options.style == .freezed)
        #expect(options.camelCase == DartOptions().camelCase)
        #expect(options.dates == DartOptions().dates)
    }
}
