"""Structural regression checks for the reviewed static inflater patch."""
import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location('jimage_patch', Path(__file__).with_name('patch-openjdk-jimage.py'))
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


class JimagePatchTests(unittest.TestCase):
    def setUp(self):
        self.original = '\n'.join([module.DECLARATION_ANCHOR, module.LOOKUP])

    def test_static_uses_exact_c_abi_and_direct_binding(self):
        result = module.patch(self.original)
        self.assertIn('extern "C" JNIEXPORT jboolean ZIP_InflateFully(void*, jlong, void*, jlong, char**);', result)
        self.assertIn('ZipInflateFully = &ZIP_InflateFully;', result)
        self.assertIn('#if defined(STATIC_BUILD) && defined(__APPLE__)', result)
        self.assertIn('#else\n' + module.LOOKUP + '\n#endif', result)
        self.assertNotIn('JNICALL ZIP_InflateFully', result)

    def test_idempotent(self):
        result = module.patch(self.original)
        self.assertEqual(result, module.patch(result))

    def test_source_drift_is_rejected(self):
        with self.assertRaises(ValueError):
            module.patch(self.original.replace('findEntry(', 'changedEntry('))

    def test_incomplete_patch_is_rejected(self):
        with self.assertRaises(ValueError):
            module.patch(self.original + '\n// LF_STATIC_JIMAGE_ZIP')


if __name__ == '__main__':
    unittest.main()
