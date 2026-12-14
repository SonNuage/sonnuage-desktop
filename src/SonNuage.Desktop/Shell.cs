using Photino.Blazor;
using SonNuage.Desktop.Services;
using SonNuage.Desktop.Tray;
using SonNuage.UI.Services;
using Microsoft.Extensions.DependencyInjection;

namespace SonNuage.Desktop;

/// <summary>
/// Fenêtre et icône de la barre système. Fermer la fenêtre la cache : la musique continue, l'icône la rouvre.
/// « Quitter » (menu de l'icône) arrête l'appli. Sans icône (Linux sans indicateur), fermer quitte.
/// </summary>
public sealed class Shell : IDisposable
{
    public const string Title = "SonNuage";

    private readonly PhotinoBlazorApp _app;
    private readonly string _icons;
    private readonly IPlayer _player;
    private readonly PageJsRuntime _page;
    private readonly Localizer _localizer;
    private ITrayIcon? _tray;
    private IWindowControl? _window;
    private bool _quitting;
    // Fenêtre native fermée (l'appli s'arrête) : plus d'Invoke possible.
    private volatile bool _closed;
    // Dernier état affiché par l'icône : le menu n'est reconstruit que s'il change.
    private (bool Playing, bool HasTrack, string Tip, string Language, string? Update)? _shown;
    private readonly UpdateService _updates;

    private readonly SingleInstance? _instance;
    // Lancée avec la session et « démarrer caché » : la fenêtre reste cachée tant qu'on ne la demande pas.
    private volatile bool _hiddenAtStart;

    public Shell(PhotinoBlazorApp app, string icons, SingleInstance? instance, bool startHidden)
    {
        _app = app;
        _icons = icons;
        _instance = instance;
        _hiddenAtStart = startHidden;
        _player = app.Services.GetRequiredService<IPlayer>();
        _page = app.Services.GetRequiredService<PageJsRuntime>();
        _localizer = app.Services.GetRequiredService<Localizer>();
        _updates = app.Services.GetRequiredService<UpdateService>();
        app.MainWindow.RegisterWindowCreatedHandler((_, _) => OnCreated());
        // Connexion Spotify : partie vers le navigateur puis revenue sans se connecter, l'attente s'arrête vite.
        var spotify = app.Services.GetRequiredService<SpotifyLoopbackAuth>();
        app.MainWindow.RegisterFocusOutHandler((_, _) => spotify.LeftApp());
        app.MainWindow.RegisterFocusInHandler((_, _) => spotify.ReturnedToApp());
        app.MainWindow.RegisterWindowClosingHandler((_, _) => OnClosing());
    }

    private void OnCreated()
    {
        _window = TrayFactory.CreateWindowControl(_app.MainWindow);
        // macOS ne relance pas l'appli (Finder, Dock) : il demande à celle qui tourne de rouvrir sa fenêtre.
        if (OperatingSystem.IsMacOS()) MacReopen.Register(Show);
        // Un second lancement : la fenêtre revient. Abonné ici, une fois la fenêtre native créée (Invoke l'exige).
        if (_instance is not null) _instance.Activated += () =>
        {
            if (!_closed) _app.MainWindow.Invoke(Show);
        };
        // Installeur lancé : il remplace l'appli puis la relance, elle doit s'arrêter.
        _updates.QuitRequested += () =>
        {
            if (!_closed) _app.MainWindow.Invoke(Quit);
        };
        _updates.Start();
        _tray = TrayFactory.Create(_icons, Title);
        if (_tray is null) return;
        _tray.Activated += Toggle;
        _player.StateChanged += () => _app.MainWindow.Invoke(Refresh);
        _localizer.Changed += () => _app.MainWindow.Invoke(Refresh);
        _updates.Changed += () =>
        {
            if (!_closed) _app.MainWindow.Invoke(Refresh);
        };
        Refresh();
        if (_hiddenAtStart) HideAtStart();
    }

    /// <summary>
    /// Seule l'icône reste (sans icône, la fenêtre reste réduite : rien d'autre ne la rouvrirait). Un système qui montre
    /// la fenêtre après sa création la ferait réapparaître : on la recache une fois la boucle de messages partie.
    /// </summary>
    private void HideAtStart()
    {
        _window?.Hide();
        _ = Task.Delay(TimeSpan.FromSeconds(1)).ContinueWith(_ =>
        {
            if (_hiddenAtStart && !_closed) _app.MainWindow.Invoke(() =>
            {
                if (_hiddenAtStart) _window?.Hide();
            });
        }, TaskScheduler.Default);
    }

    /// <summary>true : fermeture annulée, la fenêtre est seulement cachée.</summary>
    private bool OnClosing()
    {
        if (_quitting || _tray is null || _window is null)
        {
            _closed = true;
            return false;
        }
        _window.Hide();
        return true;
    }

    /// <summary>Montre la fenêtre et la passe au premier plan (thread de la fenêtre). Rien avant sa création.</summary>
    public void Show()
    {
        _hiddenAtStart = false;
        _window?.Show();
    }

    private void Toggle()
    {
        if (_window is null) return;
        if (_window.IsVisible) _window.Hide();
        else Show();
    }

    private void Refresh()
    {
        if (_tray is null) return;
        var state = _player.State;
        var track = state.Current;
        var l = _localizer;
        var tip = track is null ? Title : $"{track.Title} · {track.ArtistName}";
        var update = UpdateLabel();
        var shown = (state.IsPlaying, track is not null, tip, l.Language, update);
        if (_shown == shown) return;
        _shown = shown;

        _tray.SetToolTip(tip);
        IReadOnlyList<TrayItem> install = update is null ? [] : [new TrayItem(update, () => _ = _updates.InstallAsync()), TrayItem.Separator];
        _tray.SetMenu([
            .. install,
            new TrayItem(l["desktop.show"], Show),
            TrayItem.Separator,
            new TrayItem(state.IsPlaying ? l["player.pause"] : l["player.play"], () => Command(p => p.TogglePlayAsync()), track is not null),
            new TrayItem(l["player.next"], () => Command(p => p.NextAsync()), track is not null),
            new TrayItem(l["player.previous"], () => Command(p => p.PreviousAsync()), track is not null),
            TrayItem.Separator,
            new TrayItem(l["desktop.quit"], Quit),
        ]);
    }

    /// <summary>
    /// « Installer SonNuage X.Y.Z » quand une version attend. Rien tant que SonNuage.UI n'a pas ce texte (avant 1.25) :
    /// le menu montrerait sa clé.
    /// </summary>
    private string? UpdateLabel()
    {
        if (_updates is not { State: UpdateState.Available, Available: { } available }) return null;
        const string key = "desktop.update.tray";
        var label = _localizer[key, ("version", available.Version)];
        return label == key ? null : label;
    }

    private void Command(Func<IPlayer, Task> command) => _ = _page.DispatchAsync(() => command(_player));

    /// <summary>Délai après lequel une appli qui quitte et tourne encore est arrêtée net.</summary>
    internal static readonly TimeSpan QuitGrace = TimeSpan.FromSeconds(5);

    private void Quit()
    {
        _quitting = true;
        // Filet : la fenêtre fermée, le processus est déjà resté bloqué (verrou d'instance tenu, installeur de la mise
        // à jour qui abandonne, nouveau lancement sans réponse). Passé le délai, il s'arrête quoi qu'il arrive.
        _ = Task.Run(async () =>
        {
            await Task.Delay(QuitGrace);
            Environment.Exit(0);
        });
        _app.MainWindow.Close();
    }

    public void Dispose()
    {
        _tray?.Dispose();
        _tray = null;
    }
}
