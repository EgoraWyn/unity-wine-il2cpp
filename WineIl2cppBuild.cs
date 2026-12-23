// Copied into a mirror of the project by build.sh, never into the original.
// Invoked with: -executeMethod UnityWineIl2cpp.Build.Run -uwiOut <dir> [-uwiProfile <asset>] [-uwiExe <name.exe>]
#if UNITY_EDITOR
using System;
using System.IO;
using System.Linq;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Profile;
using UnityEditor.Build.Reporting;
using UnityEditor.SceneManagement;
using UnityEngine;

namespace UnityWineIl2cpp
{
    public static class Build
    {
        static string Arg(string name)
        {
            var args = Environment.GetCommandLineArgs();
            int i = Array.IndexOf(args, name);
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
        }

        static void UseIl2cpp() =>
            PlayerSettings.SetScriptingBackend(NamedBuildTarget.Standalone, ScriptingImplementation.IL2CPP);

        static string[] ScenesOrPlaceholder()
        {
            var scenes = EditorBuildSettings.scenes.Where(s => s.enabled).Select(s => s.path).ToArray();
            if (scenes.Length > 0) return scenes;
            const string path = "Assets/UwiPlaceholder.unity";
            var scene = EditorSceneManager.NewScene(NewSceneSetup.DefaultGameObjects, NewSceneMode.Single);
            EditorSceneManager.SaveScene(scene, path);
            return new[] { path };
        }

        public static void Run()
        {
            int code = 1;
            try
            {
                string outDir = Arg("-uwiOut") ?? throw new ArgumentException("-uwiOut is required");
                string exe = Arg("-uwiExe") ?? PlayerSettings.productName + ".exe";
                string location = Path.Combine(outDir, exe);
                string profilePath = Arg("-uwiProfile");
                BuildReport report;

                if (!string.IsNullOrEmpty(profilePath))
                {
                    var profile = AssetDatabase.LoadAssetAtPath<BuildProfile>(profilePath)
                        ?? throw new ArgumentException("Build profile not found: " + profilePath);
                    BuildProfile.SetActiveBuildProfile(profile);
                    UseIl2cpp();
                    report = BuildPipeline.BuildPlayer(new BuildPlayerWithProfileOptions
                    {
                        buildProfile = profile,
                        locationPathName = location,
                        options = BuildOptions.None,
                    });
                }
                else
                {
                    EditorUserBuildSettings.SwitchActiveBuildTarget(BuildTargetGroup.Standalone, BuildTarget.StandaloneWindows64);
                    UseIl2cpp();
                    report = BuildPipeline.BuildPlayer(new BuildPlayerOptions
                    {
                        scenes = ScenesOrPlaceholder(),
                        target = BuildTarget.StandaloneWindows64,
                        locationPathName = location,
                        options = BuildOptions.None,
                    });
                }

                var s = report.summary;
                Debug.Log($"UWI_RESULT={s.result} errors={s.totalErrors} seconds={s.totalTime.TotalSeconds:F0} output={location}");
                code = s.result == BuildResult.Succeeded ? 0 : 1;
            }
            catch (Exception e)
            {
                Debug.LogException(e);
                Debug.Log("UWI_RESULT=Exception " + e.Message);
            }
            EditorApplication.Exit(code);
        }
    }
}
#endif
