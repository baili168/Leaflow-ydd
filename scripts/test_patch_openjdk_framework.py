"""Checks for the paired HotSpot/libjava static iOS owner-image patch."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location('framework_patch', Path(__file__).with_name('patch-openjdk-framework.py'))
module = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(module)


class FrameworkPatchTests(unittest.TestCase):
    def test_both_paths_use_owning_image_only_for_static_ios(self):
        for old, new in [(module.OS_ORIGINAL, module.OS_FIXED), (module.C_ORIGINAL, module.C_FIXED)]:
            with self.subTest(function=old.splitlines()[0]):
                result = module.replace_function(old, old, new)
                self.assertIn('#if defined(STATIC_BUILD) && defined(__IOS__)', result)
                self.assertIn('image.dli_fname, RTLD_LAZY | RTLD_FIRST)', result)
                self.assertNotIn('RTLD_DEFAULT', result)
                # The pre-existing dynamic/non-Apple section remains byte-for-byte unchanged.
                self.assertEqual(result.split('#elif defined(__APPLE__)')[1], old.split('#ifdef __APPLE__')[1])

    def test_idempotent(self):
        self.assertEqual(module.OS_FIXED, module.replace_function(module.OS_FIXED, module.OS_ORIGINAL, module.OS_FIXED))
        self.assertEqual(module.C_FIXED, module.replace_function(module.C_FIXED, module.C_ORIGINAL, module.C_FIXED))

    def test_source_drift_is_rejected(self):
        with self.assertRaises(ValueError):
            module.replace_function('changed', module.OS_ORIGINAL, module.OS_FIXED)

    def test_null_terminator_is_a_c_escape_not_an_embedded_byte(self):
        for result in [module.OS_FIXED, module.C_FIXED]:
            self.assertIn("image.dli_fname[0] == '\\0'", result)
            self.assertNotIn('\0', result)

    def test_pair_is_validated_before_either_file_is_written(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            os_path = root / 'src/hotspot/os/posix/os_posix.cpp'
            c_path = root / 'src/java.base/unix/native/libjava/jni_util_md.c'
            for path in [os_path, c_path]:
                path.parent.mkdir(parents=True, exist_ok=True)
            os_path.write_text(module.OS_ORIGINAL)
            c_path.write_text('unexpected upstream source')
            with self.assertRaises(ValueError):
                module.patch_tree(root)
            self.assertEqual(os_path.read_text(), module.OS_ORIGINAL)


if __name__ == '__main__':
    unittest.main()
