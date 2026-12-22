class SourcePreference {
  int? id;
  String? key;
  String? type;
  String? title;
  String? summary;
  CheckBoxPreference? checkBoxPreference;
  SwitchPreferenceCompat? switchPreferenceCompat;
  ListPreference? listPreference;
  MultiSelectListPreference? multiSelectListPreference;
  EditTextPreference? editTextPreference;

  SourcePreference({
    this.id,
    this.key,
    this.type,
    this.title,
    this.summary,
    this.checkBoxPreference,
    this.switchPreferenceCompat,
    this.listPreference,
    this.multiSelectListPreference,
    this.editTextPreference,
  });

  static bool? _parseBool(dynamic raw) {
    if (raw is bool) return raw;
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
    }
    return null;
  }

  static List<String>? _parseStringList(dynamic raw) {
    if (raw is List) {
      return raw.map((e) => e.toString()).toList();
    }
    return null;
  }

  dynamic get value {
    if (checkBoxPreference != null) return checkBoxPreference!.value;
    if (switchPreferenceCompat != null) return switchPreferenceCompat!.value;
    if (listPreference != null) return listPreference!.value;
    if (multiSelectListPreference != null) return multiSelectListPreference!.values;
    if (editTextPreference != null) return editTextPreference!.value;
    return null;
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        'key': key,
        'id': id,
        if (title != null) 'title': title,
        if (summary != null) 'summary': summary,
        if (checkBoxPreference != null)
          'checkBoxPreference': checkBoxPreference!.toJson(),
        if (switchPreferenceCompat != null)
          'switchPreferenceCompat': switchPreferenceCompat!.toJson(),
        if (listPreference != null) 'listPreference': listPreference!.toJson(),
        if (multiSelectListPreference != null)
          'multiSelectListPreference': multiSelectListPreference!.toJson(),
        if (editTextPreference != null)
          'editTextPreference': editTextPreference!.toJson(),
      };

  factory SourcePreference.fromJson(Map<String, dynamic> json) {
    final type = json['type'] as String?;
    final lowerType = type?.toLowerCase();
    final key = json['key'] as String?;
    final id = json['id'] is int ? json['id'] as int : int.tryParse(json['id']?.toString() ?? '');
    final title = json['title']?.toString();
    final summary = json['summary']?.toString();

    return SourcePreference(
      key: key,
      type: type,
      id: id,
      title: title,
      summary: summary,
      checkBoxPreference: lowerType == 'checkbox'
          ? CheckBoxPreference(
              title: title,
              summary: summary,
              value: _parseBool(json['value']),
            )
          : (json['checkBoxPreference'] is Map
              ? CheckBoxPreference.fromJson(
                  Map<String, dynamic>.from(json['checkBoxPreference'] as Map))
              : null),
      switchPreferenceCompat: lowerType == 'switch'
          ? SwitchPreferenceCompat(
              title: title,
              summary: summary,
              value: _parseBool(json['value']),
            )
          : (json['switchPreferenceCompat'] is Map
              ? SwitchPreferenceCompat.fromJson(
                  Map<String, dynamic>.from(json['switchPreferenceCompat'] as Map))
              : null),
      listPreference: lowerType == 'list'
          ? ListPreference(
              title: title,
              summary: summary,
              entries: _parseStringList(json['entries']),
              entryValues: _parseStringList(json['entryValues']),
              value: json['value']?.toString(),
            )
          : (json['listPreference'] is Map
              ? ListPreference.fromJson(
                  Map<String, dynamic>.from(json['listPreference'] as Map))
              : null),
      multiSelectListPreference: lowerType == 'multi_select'
          ? MultiSelectListPreference(
              title: title,
              summary: summary,
              entries: _parseStringList(json['entries']),
              entryValues: _parseStringList(json['entryValues']),
              values: _parseStringList(json['value']) ??
                  _parseStringList(json['values']),
            )
          : (json['multiSelectListPreference'] is Map
              ? MultiSelectListPreference.fromJson(
                  Map<String, dynamic>.from(
                      json['multiSelectListPreference'] as Map))
              : null),
      editTextPreference: lowerType == 'text'
          ? EditTextPreference(
              title: title,
              summary: summary,
              value: json['value']?.toString(),
              text: json['text']?.toString() ?? json['value']?.toString(),
              dialogTitle: json['dialogTitle']?.toString(),
              dialogMessage: json['dialogMessage']?.toString(),
            )
          : (json['editTextPreference'] is Map
              ? EditTextPreference.fromJson(
                  Map<String, dynamic>.from(json['editTextPreference'] as Map))
              : null),
    );
  }

  factory SourcePreference.fromAniyomiDesktopJson(Map<String, dynamic> json) {
    var pref = SourcePreference.fromJson(json);
    if (pref.type?.toLowerCase() == 'list' && json['value'] != null) {
      final entryValues = _parseStringList(json['entryValues']);
      final value = json['value']?.toString();

      if (value != null && entryValues != null) {
        int index = entryValues.indexOf(value);
        if (index == -1) index = 0;
        pref.listPreference?.valueIndex = index;
      }
    }
    return pref;
  }
}

class CheckBoxPreference {
  String? title;
  String? summary;
  bool? value;

  CheckBoxPreference({this.title, this.summary, this.value});

  Map<String, dynamic> toJson() => {
        'title': title,
        'summary': summary,
        'value': value,
      };

  factory CheckBoxPreference.fromJson(Map<String, dynamic> json) {
    return CheckBoxPreference(
      title: json['title'],
      summary: json['summary'],
      value: json['value'],
    );
  }
}

class SwitchPreferenceCompat {
  String? title;
  String? summary;
  bool? value;

  SwitchPreferenceCompat({this.title, this.summary, this.value});

  Map<String, dynamic> toJson() => {
        'title': title,
        'summary': summary,
        'value': value,
      };

  factory SwitchPreferenceCompat.fromJson(Map<String, dynamic> json) {
    return SwitchPreferenceCompat(
      title: json['title'],
      summary: json['summary'],
      value: json['value'],
    );
  }
}

class ListPreference {
  String? title;
  String? summary;
  int? valueIndex;
  List<String>? entries;
  List<String>? entryValues;

  ListPreference({
    this.title,
    this.summary,
    this.valueIndex,
    this.value,
    this.entries,
    this.entryValues,
  });

  String? value;

  Map<String, dynamic> toJson() => {
        'title': title,
        'summary': summary,
        'valueIndex': valueIndex,
        'value': value,
        'entries': entries,
        'entryValues': entryValues,
      };

  factory ListPreference.fromJson(Map<String, dynamic> json) {
    return ListPreference(
      title: json['title'],
      summary: json['summary'],
      valueIndex: json['valueIndex'],
      value: json['value'],
      entries: json['entries']?.cast<String>(),
      entryValues: json['entryValues']?.cast<String>(),
    );
  }
}

class MultiSelectListPreference {
  String? title;
  String? summary;
  List<String>? entries;
  List<String>? entryValues;
  List<String>? values;

  MultiSelectListPreference({
    this.title,
    this.summary,
    this.entries,
    this.entryValues,
    this.values,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'summary': summary,
        'entries': entries?.cast<String>(),
        'entryValues': entryValues?.cast<String>(),
        'values': values?.cast<String>(),
      };

  factory MultiSelectListPreference.fromJson(Map<String, dynamic> json) {
    return MultiSelectListPreference(
      title: json['title'],
      summary: json['summary'],
      entries: (json['entries'] as List?)?.map((e) => e.toString()).toList(),
      entryValues: (json['entryValues'] as List?)?.map((e) => e.toString()).toList(),
      values: (json['values'] is List)
          ? (json['values'] as List).map((e) => e.toString()).toList()
          : (json['value'] is List)
              ? (json['value'] as List).map((e) => e.toString()).toList()
              : null,
    );
  }
}

class EditTextPreference {
  String? title;
  String? summary;
  String? value;
  String? dialogTitle;
  String? dialogMessage;
  String? text;

  EditTextPreference({
    this.title,
    this.summary,
    this.value,
    this.dialogTitle,
    this.dialogMessage,
    this.text,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'summary': summary,
        'value': value,
        'dialogTitle': dialogTitle,
        'dialogMessage': dialogMessage,
        'text': text,
      };

  factory EditTextPreference.fromJson(Map<String, dynamic> json) {
    return EditTextPreference(
      title: json['title'],
      summary: json['summary'],
      value: json['value'],
      dialogTitle: json['dialogTitle'],
      dialogMessage: json['dialogMessage'],
      text: json['text'],
    );
  }
}
