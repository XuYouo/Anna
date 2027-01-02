part of 'desktop_runtime.dart';

/// Input values are returned only to the ACP request that asked for them.
/// They never enter chat drafts, approval defaults or the provider catalogue.
class DesktopQuestion {
  DesktopQuestion.fromRequest(acp.CreateElicitationRequest request)
    : message = request.message,
      fields = [
        for (final entry in request.requestedSchema!.properties.entries)
          DesktopQuestionField(
            entry.key,
            Map<String, dynamic>.from(entry.value as Map),
            request.requestedSchema!.required?.contains(entry.key) == true,
          ),
      ] {
    if (request.mode != 'form' ||
        fields.length > 64 ||
        request.requestedSchema!.required?.any(
              (key) => !request.requestedSchema!.properties.containsKey(key),
            ) ==
            true) {
      throw const FormatException('不支持的表单');
    }
  }
  final String message;
  final List<DesktopQuestionField> fields;

  Map<String, dynamic> validate(
    Map<String, dynamic> input, {
    bool allowCustomChoices = false,
  }) {
    final result = <String, dynamic>{};
    for (final field in fields) {
      final value = field.read(
        input[field.name],
        allowCustomChoices: allowCustomChoices,
      );
      if (value != null) result[field.name] = value;
    }
    return result;
  }
}

class DesktopQuestionField {
  DesktopQuestionField(this.name, this.schema, this.required) {
    if (!const {
          'string',
          'number',
          'integer',
          'boolean',
          'array',
        }.contains(type) ||
        const {'password', 'secret'}.contains(schema['format']) ||
        name.isEmpty) {
      throw const FormatException('字段不受支持');
    }
    final items = type == 'array' ? schema['items'] : schema;
    if (items is Map) {
      final names = items['enumNames'];
      final values = items['enum'];
      if (values is List) {
        for (var i = 0; i < values.length; i++) {
          final id = values[i];
          if (id is String) {
            choices[id] = names is List && i < names.length
                ? names[i].toString()
                : id;
          }
        }
      }
      final titled = items['oneOf'] ?? items['anyOf'];
      if (titled is List) {
        for (final entry in titled.whereType<Map>()) {
          final id = entry['const'];
          if (id is String) choices[id] = entry['title']?.toString() ?? id;
        }
      }
    }
    if (type == 'array' && choices.isEmpty) {
      throw const FormatException('多选字段缺少选项');
    }
  }
  final String name;
  final Map<String, dynamic> schema;
  final bool required;
  final Map<String, String> choices = {};
  String get title => schema['title']?.toString() ?? name;
  String? get description => schema['description']?.toString();
  String get type => schema['type'] as String;
  Object? get initial => schema['default'];

  Object? read(Object? value, {bool allowCustomChoices = false}) {
    if (value == null || value == '' || value is List && value.isEmpty) {
      if (required) throw FormatException('请填写「$title」');
      return null;
    }
    bool within(num number, String min, String max) =>
        (schema[min] is! num || number >= (schema[min] as num)) &&
        (schema[max] is! num || number <= (schema[max] as num));
    switch (type) {
      case 'array':
        if (value is List &&
            value.every(
              (item) =>
                  item is String &&
                  item.isNotEmpty &&
                  (allowCustomChoices || choices.containsKey(item)),
            ) &&
            within(value.length, 'minItems', 'maxItems')) {
          return value.cast<String>().toSet().toList();
        }
      case 'boolean':
        if (value is bool) return value;
      case 'integer':
      case 'number':
        final number = type == 'integer'
            ? int.tryParse('$value')
            : num.tryParse('$value');
        if (number != null &&
            number.isFinite &&
            within(number, 'minimum', 'maximum')) {
          return number;
        }
      case 'string':
        if (value is String &&
            (allowCustomChoices ||
                choices.isEmpty ||
                choices.containsKey(value)) &&
            within(value.runes.length, 'minLength', 'maxLength')) {
          return value;
        }
    }
    throw FormatException('请检查「$title」的内容或范围');
  }
}
