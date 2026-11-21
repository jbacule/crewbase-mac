import React, { useEffect, useRef, useState } from 'react';
import { api, onEvent } from '../api.js';
import { useApp } from '../App.jsx';
import { Icon, Avatar, Empty, Modal, Markdown, bytes, timeAgo } from '../ui.jsx';

const ext = n => (n.split('.').pop() || '').toLowerCase();
const isImg = n => ['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg'].includes(ext(n));
const isText = n => ['md', 'txt', 'json', 'csv', 'js', 'ts', 'py', 'html', 'css', 'yaml', 'yml', 'log', 'sh'].includes(ext(n));
const fileUrl = (p, dl) => `/api/library/file?path=${encodeURIComponent(p)}${dl ? '&download=1' : ''}`;

function Preview({ file, onClose }) {
  const [text, setText] = useState(null);
  useEffect(() => { if (isText(file.name)) fetch(fileUrl(file.path)).then(r => r.text()).then(setText); }, [file.path]);
  return (
    <Modal title={file.name} onClose={onClose} width={820} footer={<>
      <span className="muted small">{file.agentName} · {file.folder || 'workspace'} · {bytes(file.size)}</span>
      <div className="spacer" />
      <a className="btn ghost" href={fileUrl(file.path)} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Open</a>
      <a className="btn primary" href={fileUrl(file.path, true)}><Icon name="download" size={14} /> Download</a>
    </>}>
      {isImg(file.name) ? <img className="preview-img" src={fileUrl(file.path)} alt={file.name} />
        : text !== null ? (ext(file.name) === 'md' ? <Markdown text={text} /> : <pre className="preview-text">{text.slice(0, 100000)}</pre>)
          : ext(file.name) === 'pdf' ? <iframe className="preview-pdf" src={fileUrl(file.path)} title={file.name} />
            : <div className="muted">No preview for this file type. Download it to open.</div>}
    </Modal>
  );
}

export default function LibraryPage() {
  const { agents, route, go } = useApp();
  const filterAgent = route.args[0] || '';
  const [files, setFiles] = useState([]);
  const [q, setQ] = useState('');
  const [view, setView] = useState('grid');
  const [scope, setScope] = useState('all');
  const [open, setOpen] = useState(null);
  const upRef = useRef(null);

  const load = () => api('/library').then(setFiles);
  useEffect(() => { load(); }, []);
  useEffect(() => onEvent(e => { if (e.type === 'library_changed' || (e.type === 'thread_status' && e.status === 'done')) load(); }), []);

  const shown = files.filter(f =>
    (!filterAgent || f.agentId === filterAgent) &&
    (scope !== 'recent' || Date.now() - f.mtime < 7 * 864e5) &&
    (scope !== 'uploads' || f.folder.startsWith('uploads')) &&
    (!q || f.name.toLowerCase().includes(q.toLowerCase())));

  async function upload(list) {
    const target = filterAgent || agents[0]?.id;
    const fd = new FormData();
    [...list].forEach(f => fd.append('files', f));
    await api(`/agents/${target}/upload`, { body: fd });
    load();
  }

  const title = filterAgent ? agents.find(a => a.id === filterAgent)?.name : scope === 'recent' ? 'Recent' : scope === 'uploads' ? 'Uploads' : 'All Files';

  return (
    <div className="split">
      <aside className="list-pane">
        <div className="list-head"><div className="search"><Icon name="search" size={15} /><input placeholder="Search library" value={q} onChange={e => setQ(e.target.value)} /></div></div>
        <div className="list-scroll">
          <button className={`nav-item ${!filterAgent && scope === 'all' ? 'active' : ''}`} onClick={() => { setScope('all'); go('library'); }}><Icon name="library" size={16} /> All Files</button>
          <button className={`nav-item ${!filterAgent && scope === 'recent' ? 'active' : ''}`} onClick={() => { setScope('recent'); go('library'); }}><Icon name="clock" size={16} /> Recent</button>
          <button className={`nav-item ${!filterAgent && scope === 'uploads' ? 'active' : ''}`} onClick={() => { setScope('uploads'); go('library'); }}><Icon name="paperclip" size={16} /> Uploads</button>
          <div className="nav-label">Agents</div>
          {agents.map(a => (
            <button key={a.id} className={`nav-item ${filterAgent === a.id ? 'active' : ''}`} onClick={() => { setScope('all'); go('library', a.id); }}>
              <Avatar agent={a} size={20} /> {a.name}<span className="muted small spacer-left">{files.filter(f => f.agentId === a.id).length}</span>
            </button>
          ))}
        </div>
      </aside>
      <section className="page wide" onDragOver={e => e.preventDefault()} onDrop={e => { e.preventDefault(); upload(e.dataTransfer.files); }}>
        <header className="page-head">
          <h2>{title}</h2>
          <div className="spacer" />
          <div className="seg">
            <button className={view === 'grid' ? 'on' : ''} onClick={() => setView('grid')} aria-label="Grid view"><Icon name="grid" size={15} /></button>
            <button className={view === 'list' ? 'on' : ''} onClick={() => setView('list')} aria-label="List view"><Icon name="list" size={15} /></button>
          </div>
          <button className="btn" onClick={() => upRef.current.click()}><Icon name="plus" size={14} /> Upload</button>
          <input ref={upRef} type="file" multiple hidden onChange={e => { upload(e.target.files); e.target.value = ''; }} />
        </header>
        {!shown.length ? <Empty icon="library" title="No files yet">Files you attach and files agents make show here. Drop files anywhere on this page to upload.</Empty>
          : view === 'grid' ? (
            <div className="file-grid">
              {shown.map(f => (
                <button key={f.path} className="file-card" onClick={() => setOpen(f)}>
                  <div className="file-thumb">{isImg(f.name) ? <img src={fileUrl(f.path)} alt="" loading="lazy" /> : <span className="file-ext">{ext(f.name) || 'file'}</span>}</div>
                  <div className="file-name ellipsis">{f.name.replace(/^\d{13}-/, '')}</div>
                  <div className="muted small">{f.agentName} · {timeAgo(f.mtime)}</div>
                </button>
              ))}
            </div>
          ) : (
            <table className="table">
              <thead><tr><th>Name</th><th>Agent</th><th>Folder</th><th className="num">Size</th><th className="num">Modified</th><th /></tr></thead>
              <tbody>{shown.map(f => (
                <tr key={f.path} className="clickable" onClick={() => setOpen(f)}>
                  <td>{f.name.replace(/^\d{13}-/, '')}</td><td>{f.agentName}</td><td className="muted">{f.folder || '—'}</td>
                  <td className="num">{bytes(f.size)}</td><td className="num">{timeAgo(f.mtime)}</td>
                  <td className="num"><button className="icon-btn" onClick={async e => { e.stopPropagation(); if (confirm(`Delete ${f.name}?`)) { await api(`/library/file?path=${encodeURIComponent(f.path)}`, { method: 'DELETE' }); load(); } }} aria-label="Delete file"><Icon name="trash" size={14} /></button></td>
                </tr>
              ))}</tbody>
            </table>
          )}
      </section>
      {open && <Preview file={open} onClose={() => setOpen(null)} />}
    </div>
  );
}
