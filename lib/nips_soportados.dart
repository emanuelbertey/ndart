/// NIPs declarados en NIP-11, en un solo lugar: los usa la
/// info del relay (relay.dart) y la publicación propia
/// NIP-66 (publicacion_relay.dart, tag `N` por NIP).
/// Las extensiones con letra no entran en supported_nips
/// (lista de números): se declaran aparte, sin fingir un
/// número. 7/8/19/21/27/44/49/55 son librerías del proyecto: el relay
/// no descifra DM ajenos, en el protocolo van hex, no bech32, y
/// nunca ve la clave privada ni la contraseña de un ncryptsec.
/// 65/66: se sirven y validan siempre; la publicación propia
/// hacia afuera solo con [publicacion] auto_push = true.
/// 16 (tratamiento por rango) hoy es texto de NIP-01; se
/// declara igual, probado en test/nip16_test.dart. 20
/// (resultados de comando OK/CLOSED) también es hoy texto de
/// NIP-01; se declara igual, probado en test/nip20_test.dart.
/// 96 (archivos HTTP, deprecado a favor de B7): se declara
/// por la lista 10096 que el relay guarda/difunde y los
/// helpers de cliente; el relay no es servidor de archivos.
library;

const nipsSoportados = [
  1,
  2,
  3,
  4,
  5,
  7,
  8,
  9,
  10,
  11,
  12,
  13,
  14,
  15,
  16,
  17,
  18,
  19,
  20,
  21,
  22,
  23,
  24,
  25,
  26,
  27,
  28,
  29,
  30,
  31,
  32,
  33,
  34,
  35,
  36,
  37,
  38,
  39,
  40,
  42,
  43,
  44,
  45,
  46,
  47,
  48,
  49,
  50,
  51,
  52,
  53,
  54,
  55,
  56,
  57,
  58,
  59,
  60,
  61,
  62,
  64,
  65,
  66,
  67,
  68,
  69,
  70,
  71,
  72,
  73,
  75,
  77,
  78,
  82,
  84,
  85,
  86,
  87,
  88,
  89,
  90,
  92,
  94,
  96,
  98,
  99,
];

const extensionesNipSoportadas = [
  '5A',
  '7D',
  'A0',
  'A3',
  'A4',
  'B0',
  'B7',
  'C0',
  'C7',
  'CC',
  'CD',
  'F4',
];
