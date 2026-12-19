import { useEffect, useRef, useState, type CSSProperties, type DragEvent, type FormEvent } from 'react';
import { api } from '../api';
import type {
  Feed,
  YoutubeBookmarkRow,
  YoutubeBookmarkSource,
  YoutubeBookmarksStatus,
} from '../types';
import '../styles/views/IngestView.css';

interface Toast { text: string; tone: 'ok' | 'err' | 'info' }

interface ListenResult { jobId: number | null; kind: string; message: string }
type JobStatus = 'queued' | 'running' | 'done' | 'failed';
type ImportMode = 'text' | 'url' | 'document';

type ImportResult =
  | { kind: 'text'; noteId: number; path: string }
  | { kind: 'url'; jobId: number | null; message: string }
  | {
      kind: 'document';
      jobId: number;
      status: JobStatus;
      sourcePath?: string | null;
      noteId?: number | null;
      notePath?: string | null;
      sourceId?: string | null;
      compilerJobId?: number | null;
      compilerJobStatus?: JobStatus | null;
      compilerJobCreated?: boolean | null;
      provider?: string | null;
    };

const DOCUMENT_ACCEPT = '.pdf,.docx,.pptx,.xlsx,.html,.txt,.md,.epub';

export function IngestView() {
  const [feeds, setFeeds] = useState<Feed[] | null>(null);
  const [feedUrl, setFeedUrl] = useState('');
  const [feedTitle, setFeedTitle] = useState('');
  const [feedBusy, setFeedBusy] = useState(false);
  const [toast, setToast] = useState<Toast | null>(null);

  const [ytStatus, setYtStatus] = useState<YoutubeBookmarksStatus | null>(null);
  const [ytRows, setYtRows] = useState<YoutubeBookmarkRow[] | null>(null);
  const [ytSyncBusy, setYtSyncBusy] = useState(false);
  const [ytQueueBusy, setYtQueueBusy] = useState(false);
  const [ytConfigOpen, setYtConfigOpen] = useState(false);
  const [ytPlaylistInput, setYtPlaylistInput] = useState('');
  const [ytSourceInput, setYtSourceInput] = useState<YoutubeBookmarkSource>('auto');
  const [ytCapInput, setYtCapInput] = useState('5');
  const [ytCookiesInput, setYtCookiesInput] = useState('');
  const [ytErr, setYtErr] = useState<string | null>(null);

  const [importText, setImportText] = useState('');
  const [importFile, setImportFile] = useState<File | null>(null);
  const [importBusy, setImportBusy] = useState(false);
  const [importResult, setImportResult] = useState<ImportResult | null>(null);
  const [importErr, setImportErr] = useState<string | null>(null);
  const [docJobId, setDocJobId] = useState<number | null>(null);
  const [docStatus, setDocStatus] = useState<JobStatus | null>(null);
  const docInputRef = useRef<HTMLInputElement | null>(null);
  const mode = routeMode(importFile, importText);

  const reload = async () => {
    try {
      const d = await api.feeds();
      setFeeds(d.feeds);
    } catch (e) {
      setToast({ text: String(e), tone: 'err' });
    }
  };

  const reloadYoutube = async () => {
    try {
      const [st, bm] = await Promise.all([
        api.youtube.status(),
        api.youtube.bookmarks({ limit: 30 }),
      ]);
      setYtStatus(st);
      setYtRows(bm.bookmarks);
      setYtPlaylistInput(st.config.playlist_url);
      setYtSourceInput(st.config.source);
      setYtCapInput(String(st.config.max_new_per_sync));
      setYtCookiesInput(st.config.cookies_file);
    } catch {
      // Older daemon without /api/youtube — keep section hidden quietly.
    }
  };

  useEffect(() => {
    void reload();
    void reloadYoutube();
  }, []);

  useEffect(() => {
    if (!docJobId || docStatus === 'done' || docStatus === 'failed') return;
    let cancelled = false;
    const poll = async () => {
      try {
        const res = await api.ingest.job(docJobId);
        if (!cancelled) {
          setDocStatus(res.job.status);
          const parsed = parseDocumentResult(res.job.result);
          setImportResult((current) => current?.kind === 'document' && current.jobId === docJobId
            ? { ...current, status: res.job.status, ...parsed }
            : current);
          if (res.job.status === 'failed') {
            setImportErr(res.job.error || 'document ingest failed');
          }
        }
      } catch (err) {
        if (!cancelled) setImportErr(err instanceof Error ? err.message : String(err));
      }
    };
    const timer = window.setInterval(() => { void poll(); }, 1800);
    void poll();
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [docJobId, docStatus]);

  const flash = (t: Toast) => {
    setToast(t);
    setTimeout(() => setToast(null), 2400);
  };

  const onAdd = async (e: FormEvent) => {
    e.preventDefault();
    const u = feedUrl.trim();
    if (!u) return;
    setFeedBusy(true);
    try {
      await api.addFeed(u, feedTitle.trim() || undefined);
      setFeedUrl(''); setFeedTitle('');
      await reload();
      flash({ text: 'subscribed', tone: 'ok' });
    } catch (err) {
      flash({ text: String(err), tone: 'err' });
    } finally {
      setFeedBusy(false);
    }
  };

  const onRemove = async (u: string) => {
    if (!confirm(`Unsubscribe from\n${u}?`)) return;
    await api.removeFeed(u);
    await reload();
    flash({ text: 'removed', tone: 'info' });
  };

  const onFetchNow = async (u: string) => {
    await api.fetchFeedNow(u);
    flash({ text: 'fetching now — watch the ticker', tone: 'ok' });
    setTimeout(() => reload(), 4000);
  };

  const onYoutubeSync = async () => {
    setYtSyncBusy(true);
    setYtErr(null);
    try {
      const res = await api.youtube.sync();
      await reloadYoutube();
      flash({
        text: `synced via ${res.backend}: ${res.total_seen} seen, ${res.queued} queued`,
        tone: 'ok',
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      setYtErr(msg);
      await reloadYoutube();
    } finally {
      setYtSyncBusy(false);
    }
  };

  const onYoutubeQueueNext = async (videoIds?: string[]) => {
    setYtQueueBusy(true);
    setYtErr(null);
    try {
      const res = await api.youtube.queue(videoIds ? { video_ids: videoIds } : undefined);
      await reloadYoutube();
      flash({
        text: res.queued > 0
          ? `queued ${res.queued} video${res.queued === 1 ? '' : 's'} for Listener`
          : 'nothing new to queue',
        tone: res.queued > 0 ? 'ok' : 'info',
      });
    } catch (err) {
      setYtErr(err instanceof Error ? err.message : String(err));
    } finally {
      setYtQueueBusy(false);
    }
  };

  const onYoutubeSkip = async (videoId: string, skipped: boolean) => {
    try {
      await api.youtube.skip(videoId, skipped);
      await reloadYoutube();
    } catch (err) {
      flash({ text: String(err), tone: 'err' });
    }
  };

  const onYoutubeToggleAuto = async () => {
    if (!ytStatus) return;
    try {
      const next = !ytStatus.config.enabled;
      const res = await api.youtube.updateConfig({ enabled: next });
      setYtStatus(res.status);
      flash({ text: next ? 'Watch Later auto-sync enabled' : 'Watch Later auto-sync paused', tone: 'ok' });
    } catch (err) {
      flash({ text: String(err), tone: 'err' });
    }
  };

  const onYoutubeSaveConfig = async (e: FormEvent) => {
    e.preventDefault();
    try {
      const cap = Number.parseInt(ytCapInput, 10);
      const res = await api.youtube.updateConfig({
        playlist_url: ytPlaylistInput.trim() || 'https://www.youtube.com/playlist?list=WL',
        source: ytSourceInput,
        max_new_per_sync: Number.isFinite(cap) ? Math.max(0, Math.min(cap, 100)) : 5,
        cookies_file: ytCookiesInput.trim(),
      });
      setYtStatus(res.status);
      setYtConfigOpen(false);
      flash({ text: 'YouTube sync settings saved', tone: 'ok' });
    } catch (err) {
      setYtErr(err instanceof Error ? err.message : String(err));
    }
  };

  const onImport = async (e: FormEvent) => {
    e.preventDefault();
    setImportBusy(true);
    setImportErr(null);
    setImportResult(null);
    try {
      if (importFile) {
        const res = await api.ingest.uploadDocument(importFile);
        const status = normalizeJobStatus(res.status);
        setDocJobId(res.job_id);
        setDocStatus(status);
        setImportResult({
          kind: 'document',
          jobId: res.job_id,
          status,
          sourcePath: res.source_path,
          ...parseDocumentResult(res.result),
        });
        setImportFile(null);
        if (docInputRef.current) docInputRef.current.value = '';
        return;
      }

      const trimmed = importText.trim();
      const singleUrl = parseSingleUrl(trimmed);
      if (singleUrl) {
        // "link -> source article": ingest this page, not a feed it advertises.
        const res = await api.listen(singleUrl, { exactUrl: true });
        const queued: ListenResult = { jobId: res.job_id, kind: res.kind, message: res.message };
        setImportText('');
        setImportResult({ kind: 'url', jobId: queued.jobId, message: queued.message });
        return;
      }

      if (!trimmed) return;
      const note = await api.notes.create(trimmed);
      await api.notes.escalate(note.id);
      setImportText('');
      setImportResult({ kind: 'text', noteId: note.id, path: note.path });
    } catch (err) {
      setImportErr(err instanceof Error ? err.message : String(err));
    } finally {
      setImportBusy(false);
    }
  };

  const onFileChange = (file: File | null) => {
    setImportFile(file);
    setImportErr(null);
    setImportResult(null);
  };

  const onDrop = (e: DragEvent<HTMLDivElement>) => {
    e.preventDefault();
    const file = e.dataTransfer.files?.[0] ?? null;
    if (file) onFileChange(file);
  };

  const disabled = importBusy || (!importFile && !importText.trim());

  return (
    <div className="view ingest-view">
      <div className="view-h">System · Import</div>
      <h1 className="view-title">Import anything into Mastisk.</h1>

      <section className="import-console" aria-label="Import into Mastisk">
        <div className="import-console-head">
          <div>
            <div className="import-eyebrow">New import</div>
            <h2>Paste text, paste a link, or choose a document.</h2>
          </div>
          <span className={`import-route route-${mode}`}>{routeLabel(mode)}</span>
        </div>

        <form onSubmit={onImport} className="import-form">
          <textarea
            value={importText}
            onChange={(e) => {
              setImportText(e.target.value);
              setImportErr(null);
              setImportResult(null);
            }}
            disabled={Boolean(importFile)}
            placeholder="https://example.com/post or paste a tweet thread, excerpt, transcript, article draft..."
            aria-label="Text or URL to import"
          />

          <div
            className={`import-file-drop ${importFile ? 'has-file' : ''}`}
            onDragOver={(e) => e.preventDefault()}
            onDrop={onDrop}
          >
            <input
              ref={docInputRef}
              type="file"
              accept={DOCUMENT_ACCEPT}
              onChange={(e) => onFileChange(e.target.files?.[0] ?? null)}
              className="import-file-input"
              aria-label="Document to import"
            />
            <button
              className="import-file-button"
              type="button"
              onClick={() => docInputRef.current?.click()}
            >
              Choose document
            </button>
            <span className="import-file-name">
              {importFile ? fileLabel(importFile) : 'PDF, DOCX, EPUB, HTML, TXT, MD, PPTX, XLSX'}
            </span>
            {importFile && (
              <button
                className="import-file-clear"
                type="button"
                onClick={() => {
                  onFileChange(null);
                  if (docInputRef.current) docInputRef.current.value = '';
                }}
              >
                clear
              </button>
            )}
          </div>

          <div className="import-actions">
            <div className="import-route-list" aria-label="Import routing">
              <span className={mode === 'text' ? 'active' : ''}>{'text -> note + research'}</span>
              <span className={mode === 'url' ? 'active' : ''}>{'link -> source article'}</span>
              <span className={mode === 'document' ? 'active' : ''}>{'file -> source article'}</span>
            </div>
            <button className="import-primary" type="submit" disabled={disabled}>
              {importBusy ? 'Importing' : 'Import'}
            </button>
          </div>
        </form>

        {importResult && <ImportStatus result={importResult}/>}
        {importErr && <div className="listen-err">{importErr}</div>}
      </section>

      <section className="import-section">
        <div className="import-section-head">
          <div>
            <div className="view-h">Recurring feeds {feeds && `· ${feeds.length}`}</div>
            <h2>Feeds your agents watch.</h2>
          </div>
          <span>Scout polls enabled feeds and sends matching items to Compiler.</span>
        </div>

        <form onSubmit={onAdd} className="feed-subscribe-row">
          <input
            type="url"
            required
            placeholder="https://simonwillison.net/atom/everything/"
            value={feedUrl}
            onChange={(e) => setFeedUrl(e.target.value)}
            className="listen-input"
          />
          <input
            type="text"
            placeholder="title"
            value={feedTitle}
            onChange={(e) => setFeedTitle(e.target.value)}
            className="listen-input feed-title-input"
          />
          <button type="submit" disabled={feedBusy || !feedUrl.trim()} className="import-secondary">
            {feedBusy ? 'Adding' : 'Subscribe'}
          </button>
        </form>

        {!feeds && <p className="import-loading">loading...</p>}

        {feeds && feeds.length === 0 && (
          <div className="import-empty">
            No feeds yet. Add one above or import a single link in the console.
          </div>
        )}

        {feeds && feeds.length > 0 && (
          <div className="feed-list">
            {feeds.map((f) => (
              <FeedRow key={f.url} feed={f} onRemove={onRemove} onFetchNow={onFetchNow}/>
            ))}
          </div>
        )}
      </section>

      {ytStatus && (
        <section className="import-section yt-bookmarks-section" aria-label="YouTube Watch Later">
          <div className="import-section-head">
            <div>
              <div className="view-h">
                YouTube Watch Later · {ytStatus.counts.indexed} indexed / {ytStatus.counts.total} tracked
              </div>
              <h2>Pull saved videos into your wiki.</h2>
            </div>
            <span>
              Reads Watch Later via Ardia (with yt-dlp fallback) and sends up to{' '}
              {ytStatus.config.max_new_per_sync} new videos per sync through Listener → Compiler.
            </span>
          </div>

          <div className="yt-toolbar">
            <button
              type="button"
              className="import-primary"
              disabled={ytSyncBusy}
              onClick={() => void onYoutubeSync()}
            >
              {ytSyncBusy ? 'Syncing…' : 'Sync Watch Later'}
            </button>
            {ytStatus.counts.discovered > 0 && (
              <button
                type="button"
                className="import-secondary"
                disabled={ytQueueBusy}
                onClick={() => void onYoutubeQueueNext()}
              >
                {ytQueueBusy
                  ? 'Queuing…'
                  : `Queue next ${Math.min(ytStatus.config.max_new_per_sync || 5, ytStatus.counts.discovered)}`}
              </button>
            )}
            <button
              type="button"
              className="import-secondary"
              onClick={() => void onYoutubeToggleAuto()}
            >
              {ytStatus.config.enabled
                ? `Auto-sync: on (${ytStatus.config.sync_interval_minutes}m)`
                : 'Auto-sync: off'}
            </button>
            <button
              type="button"
              className="import-secondary"
              onClick={() => setYtConfigOpen((open) => !open)}
            >
              {ytConfigOpen ? 'Hide options' : 'Options'}
            </button>
            <span className="yt-meta">
              {ytStatus.last_synced_at
                ? `last sync ${timeAgo(ytStatus.last_synced_at)} via ${ytStatus.last_backend ?? 'auto'}`
                : 'never synced'}
              {' · '}
              {ytStatus.ardia_available ? 'Ardia ready' : 'Ardia not found'}
            </span>
          </div>

          {ytConfigOpen && (
            <form onSubmit={onYoutubeSaveConfig} className="yt-config-form">
              <label>
                <span>Playlist URL</span>
                <input
                  type="url"
                  className="listen-input"
                  value={ytPlaylistInput}
                  onChange={(e) => setYtPlaylistInput(e.target.value)}
                  placeholder="https://www.youtube.com/playlist?list=WL"
                />
              </label>
              <label>
                <span>Source</span>
                <select
                  className="listen-input"
                  value={ytSourceInput}
                  onChange={(e) => setYtSourceInput(e.target.value as YoutubeBookmarkSource)}
                >
                  <option value="auto">Auto (Ardia → yt-dlp)</option>
                  <option value="ardia">Ardia browser session</option>
                  <option value="ytdlp">yt-dlp only</option>
                </select>
              </label>
              <label>
                <span>New videos per sync</span>
                <input
                  type="number"
                  min={0}
                  max={100}
                  className="listen-input"
                  value={ytCapInput}
                  onChange={(e) => setYtCapInput(e.target.value)}
                />
              </label>
              <label>
                <span>Optional cookies.txt (yt-dlp fallback)</span>
                <input
                  type="text"
                  className="listen-input"
                  value={ytCookiesInput}
                  onChange={(e) => setYtCookiesInput(e.target.value)}
                  placeholder="~/.config/yt-dlp/cookies.txt"
                />
              </label>
              <div className="yt-config-actions">
                <button type="submit" className="import-secondary">Save options</button>
              </div>
            </form>
          )}

          {(ytErr || ytStatus.last_error) && (
            <div className="listen-err">{ytErr || ytStatus.last_error}</div>
          )}

          {ytRows && ytRows.length === 0 && (
            <div className="import-empty">
              No Watch Later videos tracked yet. Sign in to YouTube in Ardia (or set a cookies file) and click Sync Watch Later.
            </div>
          )}

          {ytRows && ytRows.length > 0 && (
            <div className="feed-list">
              {ytRows.map((row) => (
                <YoutubeBookmarkItem
                  key={row.video_id}
                  row={row}
                  onQueue={(id) => void onYoutubeQueueNext([id])}
                  onSkip={(id, skipped) => void onYoutubeSkip(id, skipped)}
                />
              ))}
            </div>
          )}
        </section>
      )}

      {toast && (
        <div className="toast" style={{
          background: toast.tone === 'err' ? '#c53030' : toast.tone === 'ok' ? 'var(--fg)' : 'var(--bg-elev)',
          color: toast.tone === 'info' ? 'var(--fg)' : 'var(--fg-inv)',
          border: toast.tone === 'info' ? '1px solid var(--line)' : 'none',
        }}>{toast.text}</div>
      )}
    </div>
  );
}

function ImportStatus({ result }: { result: ImportResult }) {
  if (result.kind === 'text') {
    return (
      <div className="listen-ok">
        <span className="listen-ok-id">#{result.noteId}</span>
        <span className="listen-ok-copy">
          note saved and research queued. <em>{result.path}</em>
        </span>
      </div>
    );
  }
  if (result.kind === 'url') {
    return (
      <div className="listen-ok">
        {result.jobId !== null && <span className="listen-ok-id">#{result.jobId}</span>}
        <span className="listen-ok-copy">{result.message || 'link queued for Listener'}</span>
      </div>
    );
  }
  const done = result.status === 'done';
  const compilerText = done ? documentCompilerText(result) : null;
  return (
    <div className="listen-ok">
      <span className="listen-ok-id">#{result.jobId}</span>
      <span className="listen-ok-copy">
        document ingest <em>{result.status}</em>
        {compilerText ? `; ${compilerText}` : ''}
        {done && result.sourceId ? `; source ${result.sourceId}` : ''}
      </span>
    </div>
  );
}

function documentCompilerText(result: Extract<ImportResult, { kind: 'document' }>): string | null {
  if (!result.compilerJobId) return null;
  if (!result.compilerJobStatus) return `article compile job #${result.compilerJobId}`;
  if (result.compilerJobStatus === 'done') return `article compile done #${result.compilerJobId}`;
  if (result.compilerJobStatus === 'running') return `article compile running #${result.compilerJobId}`;
  if (result.compilerJobStatus === 'failed') return `article compile failed #${result.compilerJobId}`;
  return result.compilerJobCreated === false
    ? `article compile already queued #${result.compilerJobId}`
    : `article compile queued #${result.compilerJobId}`;
}

function routeMode(file: File | null, text: string): ImportMode {
  if (file) return 'document';
  return parseSingleUrl(text.trim()) ? 'url' : 'text';
}

function routeLabel(mode: ImportMode): string {
  if (mode === 'document') return 'document';
  if (mode === 'url') return 'link';
  return 'text';
}

function parseSingleUrl(value: string): string | null {
  if (!value || /\s/.test(value)) return null;
  try {
    const parsed = new URL(value);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? parsed.href : null;
  } catch {
    return null;
  }
}

function parseDocumentResult(result: unknown): Partial<Extract<ImportResult, { kind: 'document' }>> {
  if (!result || typeof result !== 'object') return {};
  const record = result as Record<string, unknown>;
  return {
    noteId: typeof record.note_id === 'number' ? record.note_id : null,
    notePath: typeof record.note_path === 'string' ? record.note_path : null,
    sourcePath: typeof record.source_path === 'string' ? record.source_path : null,
    sourceId: typeof record.source_id === 'string' ? record.source_id : null,
    compilerJobId: typeof record.compiler_job_id === 'number' ? record.compiler_job_id : null,
    compilerJobStatus: typeof record.compiler_job_status === 'string'
      ? normalizeJobStatus(record.compiler_job_status)
      : null,
    compilerJobCreated: typeof record.compiler_job_created === 'boolean'
      ? record.compiler_job_created
      : null,
    provider: typeof record.provider === 'string' ? record.provider : null,
  };
}

function normalizeJobStatus(status: string): JobStatus {
  return status === 'running' || status === 'done' || status === 'failed' ? status : 'queued';
}

function fileLabel(file: File): string {
  const mb = file.size / (1024 * 1024);
  const size = mb >= 1 ? `${mb.toFixed(1)} MB` : `${Math.max(1, Math.round(file.size / 1024))} KB`;
  return `${file.name} · ${size}`;
}

function FeedRow({ feed, onRemove, onFetchNow }: {
  feed: Feed;
  onRemove: (url: string) => void;
  onFetchNow: (url: string) => void;
}) {
  const last = feed.last_fetched ? timeAgo(feed.last_fetched) : 'never';
  return (
    <div style={{display:'grid',gridTemplateColumns:'1fr auto auto',gap:12,padding:'14px 16px',borderTop:'1px solid var(--line-soft)',alignItems:'center'}}>
      <div style={{overflow:'hidden'}}>
        <div style={{fontSize:14,color:'var(--fg)',overflow:'hidden',textOverflow:'ellipsis',whiteSpace:'nowrap'}}>{feed.title || feed.url}</div>
        <div style={{fontFamily:'var(--mono)',fontSize:11,color:'var(--fg-faint)',overflow:'hidden',textOverflow:'ellipsis',whiteSpace:'nowrap'}}>
          <a href={feed.url} target="_blank" rel="noreferrer" style={{color:'inherit'}}>{feed.url}</a>
        </div>
        <div style={{fontFamily:'var(--mono)',fontSize:10,color:'var(--fg-faint)',marginTop:3}}>
          last synced: <span style={{color: feed.last_fetched ? 'var(--fg-mute)' : 'var(--accent)'}}>{last}</span>
          {feed.last_etag && <span style={{marginLeft:10}}>etag cached</span>}
          {!feed.enabled && <span style={{marginLeft:10,color:'var(--accent)'}}>disabled</span>}
        </div>
      </div>
      <button onClick={() => onFetchNow(feed.url)} style={btnGhost()} title="Fetch this feed right now">
        Fetch now
      </button>
      <button onClick={() => onRemove(feed.url)} style={btnGhost('danger')} title="Unsubscribe">
        Remove
      </button>
    </div>
  );
}

function YoutubeBookmarkItem({
  row,
  onQueue,
  onSkip,
}: {
  row: YoutubeBookmarkRow;
  onQueue: (videoId: string) => void;
  onSkip: (videoId: string, skipped: boolean) => void;
}) {
  const dur = row.duration_sec ? formatDuration(row.duration_sec) : null;
  return (
    <div className="yt-row">
      <div className="yt-row-main">
        <div className="yt-row-title">
          <a href={row.url} target="_blank" rel="noreferrer">{row.title || row.video_id}</a>
        </div>
        <div className="yt-row-sub">
          <span className={`yt-pill status-${row.status}`}>{row.status}</span>
          {row.channel && <span>{row.channel}</span>}
          {dur && <span>{dur}</span>}
          {row.article_id && (
            <a href={`/a/${encodeURIComponent(row.article_id)}`} className="yt-article-link">
              Open article →
            </a>
          )}
          {row.error && <span className="yt-row-err" title={row.error}>{row.error}</span>}
        </div>
      </div>
      <div className="yt-row-actions">
        {(row.status === 'discovered' || row.status === 'failed') && (
          <button type="button" onClick={() => onQueue(row.video_id)} style={btnGhost()}>
            {row.status === 'failed' ? 'Retry' : 'Index'}
          </button>
        )}
        {row.status !== 'indexed' && (
          <button
            type="button"
            onClick={() => onSkip(row.video_id, row.status !== 'skipped')}
            style={btnGhost('danger')}
          >
            {row.status === 'skipped' ? 'Restore' : 'Skip'}
          </button>
        )}
      </div>
    </div>
  );
}

function formatDuration(sec: number): string {
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  if (h > 0) return `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
  return `${m}:${String(s).padStart(2, '0')}`;
}

function timeAgo(iso: string): string {
  const normalized = iso.includes('T') && (iso.endsWith('Z') || /[+-]\d{2}:\d{2}$/.test(iso))
    ? iso
    : iso.replace(' ', 'T') + 'Z';
  const delta = Date.now() - new Date(normalized).getTime();
  if (delta < 0) return 'just now';
  const s = Math.floor(delta / 1000);
  if (s < 60) return `${s}s ago`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ago`;
  const h = Math.floor(m / 60);
  if (h < 24) return `${h}h ago`;
  const d = Math.floor(h / 24);
  return `${d}d ago`;
}

function btnGhost(tone: 'normal' | 'danger' = 'normal'): CSSProperties {
  return {
    padding: '7px 12px',
    borderRadius: 5,
    background: 'transparent',
    color: tone === 'danger' ? 'var(--fg-mute)' : 'var(--fg)',
    fontSize: 12,
    border: '1px solid var(--line)',
    cursor: 'pointer',
  };
}
