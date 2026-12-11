using CreditShow.Core;
using CreditShow.Core.Providers;

var dataDir = Environment.GetEnvironmentVariable("CREDITSHOW_DATA_DIR");
var claudeSettings = Environment.GetEnvironmentVariable("CREDITSHOW_CLAUDE_SETTINGS");
var claudeUserState = Environment.GetEnvironmentVariable("CREDITSHOW_CLAUDE_USER_STATE");

var paths = new CreditShowPaths(
    string.IsNullOrWhiteSpace(dataDir) ? null : dataDir,
    string.IsNullOrWhiteSpace(claudeSettings) ? null : claudeSettings,
    string.IsNullOrWhiteSpace(claudeUserState) ? null : claudeUserState);

using var stdin = Console.OpenStandardInput();
using var stdout = Console.OpenStandardOutput();
using var stderr = Console.OpenStandardError();

var exitCode = await ClaudeStatusLineBridge.ExecuteBridgeAsync(
    stdin,
    stdout,
    stderr,
    paths,
    DateTimeOffset.UtcNow).ConfigureAwait(false);

return exitCode;
