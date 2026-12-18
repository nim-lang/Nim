discard """
  targets: "c js"
"""
{.push warning[Deprecated]: off.}
import std/md5
{.pop.}
import std/assertions

template main() =
  doAssert toMD5("").len == 16

  var firstDigest = default(MD5Digest)
  var secondDigest = default(MD5Digest)
  secondDigest[0] = 1
  doAssert firstDigest != secondDigest
  secondDigest = default(MD5Digest)
  secondDigest[15] = 1
  doAssert firstDigest != secondDigest

  var initializedContext: MD5Context
  var initializedDigest: MD5Digest
  md5Init(initializedContext)
  md5Final(initializedContext, initializedDigest)
  doAssert $initializedDigest == "d41d8cd98f00b204e9800998ecf8427e"
  # md5Init also resets a context that was already used.
  md5Update(initializedContext, "abc".toOpenArrayByte(0, 2))
  md5Final(initializedContext, initializedDigest)
  md5Init(initializedContext)
  md5Final(initializedContext, initializedDigest)
  doAssert $initializedDigest == "d41d8cd98f00b204e9800998ecf8427e"

  # RFC 1321, Appendix A.5 test suite.
  const vectors = [
    ("", "d41d8cd98f00b204e9800998ecf8427e"),
    ("a", "0cc175b9c0f1b6a831c399e269772661"),
    ("abc", "900150983cd24fb0d6963f7d28e17f72"),
    ("message digest", "f96b697d7cb7938d525a2f31aaf161d0"),
    ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
    ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "d174ab98d277d9f5a5611c2c9f419d9f"),
    ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57edf4a22be3c955ac49da2e2107b67a"),
  ]
  for (input, expected) in vectors:
    let digest = toMD5(input)
    doAssert $digest == expected
    doAssert getMD5(input) == expected

  # Lengths include every value 0–130 plus block and padding boundaries.
  # python3: bytes((i * 37 + 11) % 94 + 32 for i in range(n))
  proc patternedInput(n: int): string =
    result = newString(n)
    for i in 0 ..< n:
      result[i] = char((i * 37 + 11) mod 94 + 32)

  const patterned = [
    (0, "d41d8cd98f00b204e9800998ecf8427e"),
    (1, "26b17225b626fb9238849fd60eabdf60"),
    (2, "283876851298906d1c936376403b5668"),
    (3, "097d1514691896f28c5c394b012b1f49"),
    (4, "207023d8bf7121ff71a3d9f26acb42bd"),
    (5, "d3114a255dfbfc6daa47f0b46e469867"),
    (6, "3a567d008eb6a101fde7b8046d1ba747"),
    (7, "fce46d8149edc281085e4bb193e0b825"),
    (8, "9db5a935696fcf1fa4ebf1087420569b"),
    (9, "82ec8e97c8426cfb517300da0ed72337"),
    (10, "5a694a48db72e40690a2699836cc6d81"),
    (11, "ae512116dfb275e2bfa7b8d86b93b2ce"),
    (12, "9664be57531477d41088a78d0d311924"),
    (13, "28ae4a5021cdbc4cef6f78c78fcb4854"),
    (14, "e1c3c76a87cc98a6745e00c8d41f250e"),
    (15, "8e6ef359d5bb825f2bc3230a82ff72d6"),
    (16, "cad18a5d46a9e9d8c5b9e35793049d59"),
    (17, "e02f2b7dcb29c00c2691b86b4543cf58"),
    (18, "04f41fcf26c71f0c63b0fac925444b63"),
    (19, "2df05239c47dd990c39211304c22fedf"),
    (20, "1cbcd526ea3c4bfc47ef767871a55ece"),
    (21, "0cf14a5950246cdfad01194b9bfb3aed"),
    (22, "585eb32aee35469dde56c905b3693a2e"),
    (23, "3c78170e0e188adba46660cc0eee0eda"),
    (24, "afd5098fa5e672dbba7201896fd15886"),
    (25, "1e26d71b9a5d43a4390ae89a2bf95bac"),
    (26, "29bff80268b4f73348b66525e4a96e39"),
    (27, "e525672a479b063d2db5cfb484bbd820"),
    (28, "229d3383e766cfeab1fa06ad0b464d56"),
    (29, "f46f2edc0ea9862484e49d9c5ee8b680"),
    (30, "b724cf7bd4b046db5506bc5a007ae484"),
    (31, "efa20f0fb42c05d870eaefeaccb684a2"),
    (32, "b9c5724e3ac82ddc96e8d025322da486"),
    (33, "7658f3d986410fa3637797d4af90c44b"),
    (34, "03d384145ad2c9c7abf8fbda4bf78889"),
    (35, "b3d00c6a5f7805e7bc5a6ad008501372"),
    (36, "3b60daac51755c59f82b614928a5c985"),
    (37, "26adaee88352a516ed16e51bbbbe455d"),
    (38, "bbd12e3aec87dfd40ed2468f7f2ff0d7"),
    (39, "1c66efa13c63d0e38ca8f769091c12a2"),
    (40, "8ff0732ec87d3202e66cc4ddd36c7a61"),
    (41, "72e5b1c9884bc9a43e995adbdccdd1f3"),
    (42, "0e6f93212dd3d14b23b090441d826296"),
    (43, "e24f7273895b6b861b15e58dcde7d4b1"),
    (44, "317ec7072f99c8a518ec4851a3184c9e"),
    (45, "bfb91f66bebfbf171d52f0e4510e320d"),
    (46, "4403f62be8418922afb8829bd2902700"),
    (47, "c48d305239c3e1f85859e6f3ee2d0857"),
    (48, "9d84f6aaf721b652c43f626fdde1a1b0"),
    (49, "68109af6a129ee23c8ca66590c3ef0fe"),
    (50, "2716bc07d539722cbcab8908623a55b6"),
    (51, "bd28ea81c85f96d1911bedc3ee8be777"),
    (52, "bba90f6c2abd9ac744ddac172fe3e491"),
    (53, "f9600d31dc1fdd31155bd209c62a82f2"),
    (54, "db33547086d90fc2a47b706f580ec742"),
    (55, "37ce8b879061d8566341baad16e902d4"),
    (56, "7d37a418f345d6a35957a1e009d05316"),
    (57, "ab611e020637cce2725505256fbcd4cc"),
    (58, "f0534e8a3421c6b14132d3cca72375fc"),
    (59, "73847e7ba818ba22155dae43ef619e81"),
    (60, "a3e3c936bf2a4fe78f7744614c3c2382"),
    (61, "9588e7f47eba98a7af220cd63415021a"),
    (62, "32b49e61f48b2305dc83b14d44906bc7"),
    (63, "2fee792178f9e84b30c083b3c7acd13a"),
    (64, "1cfc6b52237a7283ca9d72e4afe2afdd"),
    (65, "8798d2beecc05292f61f2381142258b1"),
    (66, "8630d074597e93d54164ae3ca9f1004b"),
    (67, "94030001483daf5507915c420a58da85"),
    (68, "21541b51a50cb392da554a716f935759"),
    (69, "a920e3d8c2028660cecc0cf73dc62b68"),
    (70, "5084c424028ee79fc30e88ddda1e3c06"),
    (71, "06aa10786363a1b4e809edb78c0ae5a0"),
    (72, "55631fd881dcb27dcb08529fa51c0dcf"),
    (73, "af8029e6e9e6087d31780c98eb1dcde3"),
    (74, "4d3f2252f556df66f3cc5d82532550bc"),
    (75, "ae07830e03fbe80ee8b7f9c6a0f82299"),
    (76, "8ae22c728db4061416b9072dcfee94a0"),
    (77, "dd7ae96b33391fa06ffe2d2bf13ae44c"),
    (78, "b4ec1b2bd2354233dafb17cb9f293435"),
    (79, "2a3541c09e539788a3adc34472d12dea"),
    (80, "0f22efc87e24041d0cfc719de2ca28e1"),
    (81, "32113f6c83889282531ba52653c34ec5"),
    (82, "0b236dac84e5120f7c8d652a2c60ba92"),
    (83, "3fabdce04b8a696d4d5f28097b251e73"),
    (84, "4aebe5be334fe1399eb440caa581135f"),
    (85, "513a0e30076c59d32004a589f285260e"),
    (86, "cc7943d164bfdfde4dff4ec5b64e91ce"),
    (87, "e5eabf25090bc7944289b1c43e666a9b"),
    (88, "ca68c24caa68fad88c7a845e80d37540"),
    (89, "c03f9148034341519850155c5495fc61"),
    (90, "11df07e2a14eb68c33dc0b67cd0fbb46"),
    (91, "2dfaf3eb4e22c733100f4525f67a72bd"),
    (92, "227289cfea2fdc046abbd9cbf793bc84"),
    (93, "9885099c5fdb411facc14bb438db0207"),
    (94, "94cfd7fbd363646df2ccb5027e2c8239"),
    (95, "8c541e68a8e8c7027623e591979d7f2e"),
    (96, "58da4e1e1a4c6c9748ef33908b9956e1"),
    (97, "c990ea3dc3a4285c52a975d51ba6ba20"),
    (98, "496990ade951b37b8e7a2549b9bb7642"),
    (99, "9916be34716a1b596b0ef1acf76ef49c"),
    (100, "8114e4b0d129820d5028c67ce341a915"),
    (101, "cc356743e371d1305ee9f32011b28b80"),
    (102, "ea59320831ae1a18a85d419aeca56255"),
    (103, "47d3ffaa36ba0b47923ce3aac3693a74"),
    (104, "14d0270de39bcef0170e157cd8c5f313"),
    (105, "d6455730512868318439b70c0466286c"),
    (106, "a140ad15ec001ee019688bbc23f12070"),
    (107, "454d7a16fcecaad473e2e2b94cb37443"),
    (108, "4a26597065fe3a963dc55f6b2cd5f2f7"),
    (109, "b93bfffed49eecfc277aa61d9c9369b4"),
    (110, "a8e56ef0b725e3de8835c5be340146a8"),
    (111, "9b1f09c9e831792058785f7f168ea457"),
    (112, "40e8385c3c37322bac61cbd49c124ba0"),
    (113, "c5afb25d2af6f51910d67dd8999e2831"),
    (114, "377ef18f793a3e5cc29c782f19be9b4d"),
    (115, "a8279159451f728cd3b448009dc8d461"),
    (116, "6c340ba2b1f46e028f727664e769ee13"),
    (117, "25fba47ff9156561d67412f9dd5477b4"),
    (118, "22e614d24c0d98cdcb4c1671ee25b0ac"),
    (119, "307d5433d113fff02d8571c488e5c402"),
    (120, "c8bc4cfac859a37c9a33875dac4ce75b"),
    (121, "ff3097ca8b2c0b81d591e07efab82a93"),
    (122, "1feda2d32b8086e05a44ab5984cdcd42"),
    (123, "ee34f125c27c28075405bd595e51de8c"),
    (124, "4dbe8a208013ae68441832aa536cb52d"),
    (125, "c32d12456f6a94ca7accd4b12c89711d"),
    (126, "279c0546def0769facc56c9305cc2d13"),
    (127, "1918a4ec9470c471bcc454c91e153725"),
    (128, "165d515feb01bdf284599859437f4273"),
    (129, "2e12be5fb87cb87c15cddfa15e76190d"),
    (130, "fb14df5460e43c73defcd20fd7f3d404"),
    (255, "6216ecc78782106b6e578a7d31c28837"),
    (256, "a7363a9519bee1b69367920c0695831b"),
    (511, "a07ddb36160f3c25b83736440a78e55c"),
    (512, "557e5b551bf3a0b641bef27c5269cfa4"),
    (1000, "16e8a030eeb58071a7197198dc1e820a"),
    (4097, "33a2505abc8d21ef6d711ed77a87ab82"),
  ]
  static:
    # The VM handles the full patterned table; split updates remain runtime-only.
    for (length, expected) in patterned:
      doAssert $toMD5(patternedInput(length)) == expected
  for (length, expected) in patterned:
    let input = patternedInput(length)
    let oneShot = toMD5(input)
    doAssert $oneShot == expected
    doAssert getMD5(input) == expected
    if input.len > 0:
      var cstrCtx: MD5Context
      var cstrDigest: MD5Digest
      var mutableInput = input
      md5Init(cstrCtx)
      md5Update(cstrCtx, mutableInput.cstring, mutableInput.len)
      md5Final(cstrCtx, cstrDigest)
      doAssert cstrDigest == oneShot
    var mutableInput = input
    if input.len <= 130:
      for split in 0..input.len:
        var ctx: MD5Context
        var actual: MD5Digest
        md5Init(ctx)
        if split > 0: md5Update(ctx, mutableInput.toOpenArrayByte(0, split - 1))
        if split < input.len: md5Update(ctx, mutableInput.toOpenArrayByte(split, input.len - 1))
        md5Final(ctx, actual)
        doAssert actual == oneShot
    var ctx: MD5Context
    var actual: MD5Digest
    md5Init(ctx)
    var offset = 0
    while offset < input.len:
      let last = min(offset + 6, input.len)
      md5Update(ctx, mutableInput.toOpenArrayByte(offset, last - 1))
      offset = last
    md5Final(ctx, actual)
    doAssert actual == oneShot

static:
  doAssert $toMD5("") == "d41d8cd98f00b204e9800998ecf8427e"
  doAssert $toMD5("a") == "0cc175b9c0f1b6a831c399e269772661"
  doAssert $toMD5("abc") == "900150983cd24fb0d6963f7d28e17f72"
  doAssert $toMD5("message digest") == "f96b697d7cb7938d525a2f31aaf161d0"
  doAssert $toMD5("abcdefghijklmnopqrstuvwxyz") == "c3fcd3d76192e4007dfb496cca67e13b"
  doAssert $toMD5("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") == "d174ab98d277d9f5a5611c2c9f419d9f"
  doAssert $toMD5("12345678901234567890123456789012345678901234567890123456789012345678901234567890") == "57edf4a22be3c955ac49da2e2107b67a"
main()
