# speech-engine.ps1 — Windows System.Speech Recognition Engine
# ═══════════════════════════════════════════════════════════════
# 100% LOCAL. No API keys. No cloud. No internet required.
# Uses Windows built-in System.Speech.Recognition.
# Outputs JSON events to stdout for Electron main.js to parse.
# Debug/status messages go to stderr.
# ═══════════════════════════════════════════════════════════════

# Set process priority to High for best mic access
[System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'High'

# Load the System.Speech assembly (built into Windows)
Add-Type -AssemblyName System.Speech

# Get assembly path for C# compilation
$speechAsmPath = [System.Speech.Recognition.SpeechRecognitionEngine].Assembly.Location

$engineCode = @'
using System;
using System.IO;
using System.Speech.Recognition;
using System.Threading;
using System.Globalization;

public static class WakeEngine
{
    static SpeechRecognitionEngine engine;
    static Grammar wakeGrammar;
    static DictationGrammar dictGrammar;
    static volatile bool isCommandMode = false;
    static Timer commandTimer;
    static readonly object syncLock = new object();
    static volatile bool isShuttingDown = false;
    static volatile bool isSwitchingMode = false;
    static long lastModeSwitch = 0;

    public static void Run()
    {
        // Create engine with best available English recognizer
        engine = CreateEngine();

        // ── HARD-CODED MIC CLAIM ──────────────────────────────────
        // Aggressively claim the default audio input device.
        // If another app has it, retry until we get it.
        ClaimMicrophone();

        // Build grammars
        BuildWakeGrammar();
        dictGrammar = new DictationGrammar();
        dictGrammar.Name = "dictation";

        // Wire events
        engine.SpeechRecognized += OnRecognized;
        engine.SpeechRecognitionRejected += OnRejected;
        engine.AudioStateChanged += OnAudioState;

        // Start in wake mode
        engine.LoadGrammar(wakeGrammar);
        engine.RecognizeAsync(RecognizeMode.Multiple);

        Out("ready", "");
        Out("mic-status", "active");
        Log("Listening for wake words: Claude, Maurice (+ all variants)");
        Log("Grammar mode — ultra-fast local matching, no cloud");

        // Start stdin reader for commands from Electron main process
        var stdinThread = new Thread(ReadStdin);
        stdinThread.IsBackground = true;
        stdinThread.Start();

        // ── MIC WATCHDOG ──────────────────────────────────────────
        // Every 5 seconds, check mic is still ours. Reclaim if lost.
        while (!isShuttingDown)
        {
            Thread.Sleep(5000);
            try
            {
                if (engine.AudioState == AudioState.Stopped)
                {
                    Log("WATCHDOG: Audio stopped — mic may have been stolen. Reclaiming...");
                    Out("mic-status", "lost");
                    RestartEngine();
                }
            }
            catch (Exception ex)
            {
                Log("WATCHDOG error: " + ex.Message);
            }
        }
    }

    // ── Mic Claim ─────────────────────────────────────────────────
    static void ClaimMicrophone()
    {
        int attempts = 0;
        while (!isShuttingDown)
        {
            try
            {
                engine.SetInputToDefaultAudioDevice();
                Log("Microphone CLAIMED — exclusive listener active");
                Out("mic-status", "active");
                return;
            }
            catch (Exception ex)
            {
                attempts++;
                if (attempts == 1)
                {
                    Log("Cannot access microphone: " + ex.Message);
                    Out("mic-status", "error");
                }
                if (attempts % 4 == 0)
                    Log("Still waiting for microphone... (attempt " + attempts + ")");
                Thread.Sleep(2000);
            }
        }
    }

    // ── Engine Creation ───────────────────────────────────────────
    static SpeechRecognitionEngine CreateEngine()
    {
        string[] cultures = { "en-GB", "en-US", "en-AU", "en-NZ", "en-CA", "en-IN" };
        foreach (var c in cultures)
        {
            try
            {
                var eng = new SpeechRecognitionEngine(new CultureInfo(c));
                Log("Speech recognizer: " + c);
                return eng;
            }
            catch { }
        }
        // Fallback to system default
        Log("Speech recognizer: system default");
        return new SpeechRecognitionEngine();
    }

    // ── Wake Word Grammar ─────────────────────────────────────────
    // All variants the engine will match at the AUDIO level.
    // This is better than regex — the speech engine itself does
    // the fuzzy matching against these specific words.
    static void BuildWakeGrammar()
    {
        var claudeWords = new Choices(
            "claude", "cloud", "clod", "cord", "clawed",
            "cored", "clyde", "claw", "clore", "claud",
            "clawd", "klod", "klawd", "cloyd", "clawed"
        );
        var mauriceWords = new Choices(
            "maurice", "morris", "moris", "morice",
            "maris", "mors", "maurus", "morris"
        );
        var prefix = new Choices("hey", "hello", "hi", "ok", "okay", "yo");

        // Pattern: [optional prefix] + claude_variant
        var gb1 = new GrammarBuilder();
        gb1.Append(new GrammarBuilder(prefix), 0, 1);
        gb1.Append(new GrammarBuilder(claudeWords));

        // Pattern: [optional prefix] + maurice_variant
        var gb2 = new GrammarBuilder();
        gb2.Append(new GrammarBuilder(prefix), 0, 1);
        gb2.Append(new GrammarBuilder(mauriceWords));

        var allWake = new Choices();
        allWake.Add(gb1);
        allWake.Add(gb2);

        wakeGrammar = new Grammar(new GrammarBuilder(allWake));
        wakeGrammar.Name = "wake";
    }

    // ── Recognition Events ────────────────────────────────────────
    static void OnRecognized(object sender, SpeechRecognizedEventArgs e)
    {
        if (e.Result == null) return;
        var text = e.Result.Text.ToLower().Trim();
        var confidence = e.Result.Confidence;

        lock (syncLock)
        {
            if (isCommandMode)
            {
                // Command mode — capture dictated speech
                if (confidence < 0.20f || text.Length < 2) return;
                Log("COMMAND: \"" + text + "\" (" + (confidence * 100).ToString("F0") + "%)");
                Out("command", text, confidence);
                SwitchToWakeMode();
            }
            else
            {
                // Wake mode — check which wake word
                if (confidence < 0.35f) return;

                string keyword = "claude";
                string[] mVariants = { "maurice", "morris", "moris", "morice", "maris", "mors", "maurus" };
                foreach (var v in mVariants)
                {
                    if (text.Contains(v)) { keyword = "maurice"; break; }
                }

                Log("WAKE: \"" + text + "\" -> " + keyword + " (" + (confidence * 100).ToString("F0") + "%)");
                Out("wake", keyword, confidence);

                if (keyword == "claude")
                {
                    // Switch to dictation for command capture
                    SwitchToCommandMode();
                }
                // Maurice just sends the event — stays in wake mode
            }
        }
    }

    static void OnRejected(object sender, SpeechRecognitionRejectedEventArgs e)
    {
        // Normal in wake mode — background speech doesn't match grammar
    }

    static void OnAudioState(object sender, AudioStateChangedEventArgs e)
    {
        // Ignore audio state changes during/shortly after mode switches
        if (isSwitchingMode) return;
        long now = DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;
        if (now - lastModeSwitch < 2000) return; // suppress for 2s after switch
        if (e.AudioState == AudioState.Stopped && !isShuttingDown)
        {
            Log("Audio state STOPPED — another app may have grabbed the mic");
            Out("mic-status", "lost");
        }
    }

    // ── Mode Switching ────────────────────────────────────────────
    static void SwitchToCommandMode()
    {
        isCommandMode = true;
        isSwitchingMode = true;
        lastModeSwitch = DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;
        try
        {
            try { engine.RecognizeAsyncCancel(); } catch { }
            Thread.Sleep(50);
            engine.UnloadAllGrammars();
            engine.LoadGrammar(dictGrammar);
            engine.RecognizeAsync(RecognizeMode.Multiple);
            isSwitchingMode = false;
            Out("mode", "command");
            Log("COMMAND MODE active (10s window) — speak your command");
        }
        catch (Exception ex)
        {
            isSwitchingMode = false;
            Log("Switch to command mode failed: " + ex.Message);
            SwitchToWakeMode();
            return;
        }

        // 10-second timeout — auto-return to wake mode
        if (commandTimer != null) commandTimer.Dispose();
        commandTimer = new Timer(delegate
        {
            lock (syncLock)
            {
                if (isCommandMode)
                {
                    Log("Command window timed out (10s)");
                    Out("command-timeout", "");
                    SwitchToWakeMode();
                }
            }
        }, null, 10000, Timeout.Infinite);
    }

    static void SwitchToWakeMode()
    {
        isCommandMode = false;
        isSwitchingMode = true;
        lastModeSwitch = DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;
        if (commandTimer != null) { commandTimer.Dispose(); commandTimer = null; }
        try
        {
            try { engine.RecognizeAsyncCancel(); } catch { }
            Thread.Sleep(50);
            engine.UnloadAllGrammars();
            engine.LoadGrammar(wakeGrammar);
            engine.RecognizeAsync(RecognizeMode.Multiple);
            isSwitchingMode = false;
            Out("mode", "wake");
            Log("WAKE MODE active — listening for Claude / Maurice");
        }
        catch (Exception ex)
        {
            isSwitchingMode = false;
            Log("Switch to wake mode failed: " + ex.Message);
            RestartEngine();
        }
    }

    // ── Engine Restart (mic recovery) ─────────────────────────────
    static void RestartEngine()
    {
        Log("Restarting engine (mic recovery)...");
        try { engine.RecognizeAsyncCancel(); } catch { }
        try { engine.UnloadAllGrammars(); } catch { }

        try
        {
            engine.SetInputToDefaultAudioDevice();
            engine.LoadGrammar(wakeGrammar);
            isCommandMode = false;
            engine.RecognizeAsync(RecognizeMode.Multiple);
            Out("mic-status", "reclaimed");
            Log("Engine restarted — mic RECLAIMED");
        }
        catch (Exception ex)
        {
            Log("Engine restart failed: " + ex.Message);
            Out("mic-status", "error");
        }
    }

    // ── Stdin Commands (from Electron main.js) ────────────────────
    static void ReadStdin()
    {
        try
        {
            string line;
            while ((line = Console.ReadLine()) != null)
            {
                line = line.Trim();
                if (string.IsNullOrEmpty(line)) continue;

                if (line.Contains("\"wake\""))
                {
                    // Manual wake (orb clicked) — switch to command mode
                    lock (syncLock)
                    {
                        if (isCommandMode)
                        {
                            Log("Manual wake ignored — already in command mode");
                            continue;
                        }
                        Log("Manual wake via orb click");
                        Out("wake", "claude", 1.0f);
                        SwitchToCommandMode();
                    }
                }
                else if (line.Contains("\"reset\""))
                {
                    // Force reset to wake mode
                    lock (syncLock)
                    {
                        Log("Reset command received");
                        SwitchToWakeMode();
                    }
                }
            }
        }
        catch (Exception ex)
        {
            Log("Stdin reader stopped: " + ex.Message);
        }
    }

    // ── Output Helpers ────────────────────────────────────────────
    static void Out(string evt, string data, float confidence = -1f)
    {
        string json;
        if (confidence >= 0)
            json = "{\"event\":\"" + evt + "\",\"text\":\"" + Esc(data) +
                   "\",\"confidence\":" + confidence.ToString("F2", CultureInfo.InvariantCulture) + "}";
        else
            json = "{\"event\":\"" + evt + "\",\"text\":\"" + Esc(data) + "\"}";
        Console.WriteLine(json);
        Console.Out.Flush();
    }

    static string Esc(string s)
    {
        if (s == null) return "";
        return s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\n", " ").Replace("\r", "");
    }

    static void Log(string msg)
    {
        Console.Error.WriteLine("[SPEECH] " + msg);
        Console.Error.Flush();
    }
}
'@

# Compile the C# engine
try {
    Add-Type -TypeDefinition $engineCode -ReferencedAssemblies @($speechAsmPath)
    Write-Host "[SPEECH] Engine compiled successfully" -ForegroundColor Green
} catch {
    Write-Error "Failed to compile speech engine: $_"
    Write-Error "Ensure Windows Speech Recognition components are available."
    Write-Error "Go to Settings > Time & Language > Speech and check your language pack."
    Read-Host "Press Enter to exit"
    exit 1
}

# Run the engine (blocks forever)
[WakeEngine]::Run()
