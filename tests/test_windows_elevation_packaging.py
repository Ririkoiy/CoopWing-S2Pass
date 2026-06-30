import ast
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FLUTTER_ROOT = ROOT / "coopwing_client"
RUNNER_CMAKE = FLUTTER_ROOT / "windows" / "runner" / "CMakeLists.txt"
UAC_PROPS = FLUTTER_ROOT / "windows" / "runner" / "require_administrator.props"
PRIVATE_PACKAGE_GLOB = "package_*_windows.ps1"
BACKEND_SERVER = ROOT / "backend" / "server.py"
PROCESS_MANAGER = FLUTTER_ROOT / "lib" / "services" / "backend_process_manager.dart"


class WindowsElevationPackagingTests(unittest.TestCase):
    def test_runner_link_settings_request_administrator(self):
        props = UAC_PROPS.read_text(encoding="utf-8")
        self.assertIn("<EnableUAC>true</EnableUAC>", props)
        self.assertIn(
            "<UACExecutionLevel>RequireAdministrator</UACExecutionLevel>",
            props,
        )
        self.assertIn("<UACUIAccess>false</UACUIAccess>", props)

    def test_runner_build_includes_manifest_and_uac_props(self):
        cmake = RUNNER_CMAKE.read_text(encoding="utf-8")
        self.assertIn('"runner.exe.manifest"', cmake)
        self.assertIn(
            'VS_USER_PROPS "${CMAKE_CURRENT_SOURCE_DIR}/require_administrator.props"',
            cmake,
        )

    def test_private_package_scripts_are_not_public_source(self):
        self.assertEqual(list(ROOT.glob(PRIVATE_PACKAGE_GLOB)), [])

    def test_packaged_backend_is_started_as_direct_child(self):
        source = PROCESS_MANAGER.read_text(encoding="utf-8")
        self.assertIn("await Process.start(", source)
        self.assertIn("includeParentEnvironment: true", source)
        self.assertNotIn("runas", source.lower())

    def test_backend_main_has_no_startup_nic_mutation_calls(self):
        tree = ast.parse(BACKEND_SERVER.read_text(encoding="utf-8"))
        main = next(
            node
            for node in tree.body
            if isinstance(node, ast.FunctionDef) and node.name == "main"
        )
        called_attributes = {
            node.func.attr
            for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
        }
        self.assertNotIn("startup_cleanup_stale_leases", called_attributes)
        self.assertNotIn("auto_allocate_on_admin_startup", called_attributes)
        self.assertNotIn("ensure_secondary_ip", called_attributes)


if __name__ == "__main__":
    unittest.main()
