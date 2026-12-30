enum AppIconVariant {
  ink,
  cobalt,
  camellia,
  paper,
  mint,
  orbit;

  String get storageValue => name;
  String get assetPath => 'assets/common/app_icon_$storageValue.png';
  bool get isDefault => this == ink;

  static AppIconVariant fromStorageValue(String? value) {
    final normalized = value?.trim().toLowerCase();
    return values.firstWhere(
      (variant) => variant.storageValue == normalized,
      orElse: () => ink,
    );
  }
}
