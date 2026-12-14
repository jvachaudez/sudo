using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Windows.Forms;

internal static class SudoLauncher
{
    private static readonly byte[] Marker = Encoding.ASCII.GetBytes("SUDO-SFX-1");

    [STAThread]
    private static int Main()
    {
        Form splash = null;
        string fallbackTempDir = null;
        try
        {
            Application.EnableVisualStyles();
            splash = new Form
            {
                Text = "SUDO",
                Width = 420,
                Height = 130,
                StartPosition = FormStartPosition.CenterScreen,
                ControlBox = false
            };
            Label label = new Label
            {
                Text = "Pr?paration de SUDO en cours...",
                Dock = DockStyle.Fill,
                TextAlign = System.Drawing.ContentAlignment.MiddleCenter
            };
            splash.Controls.Add(label);
            splash.Show();
            splash.Refresh();

            string exePath = Assembly.GetExecutingAssembly().Location;
            string exeName = Path.GetFileNameWithoutExtension(exePath);
            string variant = DetectVariant(exeName);
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string appRoot = Path.Combine(localAppData, "SUDO-" + variant, "app");

            string launcherPath = null;
            using (FileStream input = File.OpenRead(exePath))
            {
                if (input.Length < Marker.Length + sizeof(long))
                    throw new InvalidDataException("Archive SUDO absente.");

                input.Seek(-Marker.Length - sizeof(long), SeekOrigin.End);
                long payloadLength;
                using (BinaryReader reader = new BinaryReader(input, Encoding.UTF8, true))
                {
                    payloadLength = reader.ReadInt64();
                    byte[] markerBytes = reader.ReadBytes(Marker.Length);
                    if (markerBytes.Length != Marker.Length)
                        throw new InvalidDataException("Archive SUDO invalide.");
                    for (int i = 0; i < Marker.Length; i++)
                    {
                        if (markerBytes[i] != Marker[i])
                            throw new InvalidDataException("Archive SUDO invalide.");
                    }
                }

                long payloadOffset = input.Length - Marker.Length - sizeof(long) - payloadLength;
                if (payloadLength <= 0 || payloadOffset < 0)
                    throw new InvalidDataException("Taille de l'archive SUDO invalide.");

                string versionKey = ComputeVersionKey(input, exeName, payloadOffset, payloadLength);
                string extractDir = Path.Combine(appRoot, versionKey);
                string readyMarker = Path.Combine(extractDir, ".sudo-ready");
                string cachedLauncher = Path.Combine(extractDir, "SUDO", "Lancer-SUDO.bat");

                if (File.Exists(cachedLauncher) && File.Exists(readyMarker))
                {
                    launcherPath = cachedLauncher;
                }
                else
                {
                    label.Text = "Premi?re pr?paration de SUDO (une seule fois)...";
                    splash.Refresh();
                    try
                    {
                        ExtractPayload(input, payloadOffset, payloadLength, extractDir, readyMarker);
                        CleanupOldVersions(appRoot, versionKey);
                        launcherPath = cachedLauncher;
                    }
                    catch (Exception)
                    {
                        // Fallback: if persistent cache is locked/unwritable, extract to temp for this session.
                        fallbackTempDir = Path.Combine(Path.GetTempPath(), "S-" + Guid.NewGuid().ToString("N").Substring(0, 12));
                        Directory.CreateDirectory(fallbackTempDir);
                        string zipPath = Path.Combine(fallbackTempDir, "SUDO.zip");
                        ExtractZipToPath(input, payloadOffset, payloadLength, zipPath);
                        ZipFile.ExtractToDirectory(zipPath, fallbackTempDir);
                        File.Delete(zipPath);
                        launcherPath = Path.Combine(fallbackTempDir, "SUDO", "Lancer-SUDO.bat");
                    }
                }
            }

            if (launcherPath == null || !File.Exists(launcherPath))
                throw new FileNotFoundException("Lanceur SUDO introuvable apr?s extraction.", launcherPath ?? string.Empty);

            splash.Close();
            splash.Dispose();
            splash = null;

            ProcessStartInfo start = new ProcessStartInfo("cmd.exe", "/d /s /c \"\"" + launcherPath + "\" --wait\"");
            start.WorkingDirectory = Path.GetDirectoryName(launcherPath);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            using (Process process = Process.Start(start))
            {
                process.WaitForExit();
                if (process.ExitCode != 0)
                    throw new Exception("Le lanceur SUDO s'est termin? avec le code " + process.ExitCode + ".");
            }
            return 0;
        }
        catch (Exception error)
        {
            if (splash != null) { splash.Close(); splash.Dispose(); }
            MessageBox.Show("Impossible de lancer SUDO :\n\n" + error.Message, "SUDO", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            if (fallbackTempDir != null)
            {
                TryDeleteDirectory(fallbackTempDir);
            }
        }
    }

    private static string DetectVariant(string exeName)
    {
        string name = (exeName ?? string.Empty).ToLowerInvariant();
        if (name.IndexOf("python", StringComparison.Ordinal) >= 0) return "Python";
        if (name.IndexOf("-c", StringComparison.Ordinal) >= 0 || name.EndsWith("c", StringComparison.Ordinal)) return "C";
        return "Portable";
    }

    private static string ComputeVersionKey(FileStream input, string exeName, long payloadOffset, long payloadLength)
    {
        // Hash identity + small payload samples (start/middle/end).
        // Fast (no full ~900MB read) but changes when packaged content changes.
        string identity = (exeName ?? "SUDO") + "|" + payloadOffset.ToString() + "|" + payloadLength.ToString();
        using (SHA1 sha1 = SHA1.Create())
        {
            byte[] idBytes = Encoding.UTF8.GetBytes(identity);
            sha1.TransformBlock(idBytes, 0, idBytes.Length, null, 0);

            byte[] buffer = new byte[64 * 1024];
            long[] sampleOffsets = new long[]
            {
                0,
                Math.Max(0, payloadLength / 2),
                Math.Max(0, payloadLength - buffer.Length)
            };
            for (int i = 0; i < sampleOffsets.Length; i++)
            {
                long sampleOffset = sampleOffsets[i];
                long remaining = Math.Min(buffer.Length, payloadLength - sampleOffset);
                input.Position = payloadOffset + sampleOffset;
                while (remaining > 0)
                {
                    int count = input.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
                    if (count == 0) break;
                    sha1.TransformBlock(buffer, 0, count, null, 0);
                    remaining -= count;
                }
            }

            sha1.TransformFinalBlock(new byte[0], 0, 0);
            byte[] hash = sha1.Hash;
            StringBuilder sb = new StringBuilder(16);
            for (int i = 0; i < 8 && i < hash.Length; i++) sb.Append(hash[i].ToString("x2"));
            return "v-" + sb.ToString();
        }
    }

    private static void ExtractPayload(FileStream input, long payloadOffset, long payloadLength, string extractDir, string readyMarker)
    {
        string parent = Path.GetDirectoryName(extractDir);
        Directory.CreateDirectory(parent);
        string tempDir = Path.Combine(parent, ".extracting-" + Guid.NewGuid().ToString("N"));
        string zipPath = Path.Combine(tempDir, "SUDO.zip");
        try
        {
            ForceDeleteDirectory(extractDir);
            Directory.CreateDirectory(tempDir);

            ExtractZipToPath(input, payloadOffset, payloadLength, zipPath);
            ZipFile.ExtractToDirectory(zipPath, tempDir);
            File.Delete(zipPath);

            string stagedApp = Path.Combine(tempDir, "SUDO");
            if (!Directory.Exists(stagedApp))
                throw new InvalidDataException("Archive SUDO invalide : dossier SUDO absent.");

            File.WriteAllText(Path.Combine(tempDir, ".sudo-ready"), DateTime.UtcNow.ToString("o"));

            ForceDeleteDirectory(extractDir);
            Directory.Move(tempDir, extractDir);
        }
        catch
        {
            TryDeleteDirectory(tempDir);
            throw;
        }
    }

    private static void ExtractZipToPath(FileStream input, long payloadOffset, long payloadLength, string zipPath)
    {
        input.Position = payloadOffset;
        using (FileStream output = File.Create(zipPath))
        {
            byte[] buffer = new byte[1024 * 1024];
            long remaining = payloadLength;
            while (remaining > 0)
            {
                int count = input.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
                if (count == 0) throw new EndOfStreamException("Archive SUDO tronqu?e.");
                output.Write(buffer, 0, count);
                remaining -= count;
            }
        }
    }

    private static void CleanupOldVersions(string appRoot, string currentVersionKey)
    {
        try
        {
            if (!Directory.Exists(appRoot)) return;
            string[] dirs = Directory.GetDirectories(appRoot);
            for (int i = 0; i < dirs.Length; i++)
            {
                string dir = dirs[i];
                string name = Path.GetFileName(dir);
                if (string.Equals(name, currentVersionKey, StringComparison.OrdinalIgnoreCase)) continue;
                // Keep only the current extracted version to limit disk usage.
                ForceDeleteDirectory(dir);
            }
        }
        catch
        {
            // Cleanup is best-effort; the launcher must still run.
        }
    }

    private static void ForceDeleteDirectory(string path)
    {
        if (string.IsNullOrEmpty(path) || !Directory.Exists(path)) return;
        try
        {
            ClearReadOnlyAttributes(path);
        }
        catch
        {
            // Best-effort.
        }
        try
        {
            Directory.Delete(path, true);
        }
        catch
        {
            // Best-effort: caller may retry/fallback.
        }
    }

    private static void TryDeleteDirectory(string path)
    {
        try
        {
            if (!string.IsNullOrEmpty(path) && Directory.Exists(path))
            {
                ClearReadOnlyAttributes(path);
                Directory.Delete(path, true);
            }
        }
        catch
        {
            // Best-effort.
        }
    }

    private static void ClearReadOnlyAttributes(string directory)
    {
        string[] files = Directory.GetFiles(directory, "*", SearchOption.AllDirectories);
        for (int i = 0; i < files.Length; i++)
        {
            try
            {
                FileAttributes attrs = File.GetAttributes(files[i]);
                if ((attrs & FileAttributes.ReadOnly) != 0)
                {
                    File.SetAttributes(files[i], attrs & ~FileAttributes.ReadOnly);
                }
            }
            catch
            {
                // Best-effort.
            }
        }
    }
}
