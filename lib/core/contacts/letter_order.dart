/// The Cyrillic alphabet in dictionary order, Ukrainian and Russian letters together: Unicode puts
/// ґ, є, і, ї and ё after я.
const _cyrillic = 'абвгґдеёєжзиіїйклмнопрстуфхцчшщъыьэюя';

final _rank = {for (var i = 0; i < _cyrillic.length; i++) _cyrillic.codeUnitAt(i): 0x0430 + i};

/// Whether [letter] (either case) has its own section in the contacts index.
bool isCyrillicLetter(String letter) => letter.length == 1 && _rank.containsKey(letter.toLowerCase().codeUnitAt(0));

/// Orders two lowercased names as [String.compareTo] does, with Cyrillic in dictionary order.
int compareNames(String a, String b) {
  final length = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final x = a.codeUnitAt(i), y = b.codeUnitAt(i);
    if (x == y) continue;
    return (_rank[x] ?? x).compareTo(_rank[y] ?? y);
  }
  return a.length.compareTo(b.length);
}
