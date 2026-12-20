const statusLine = document.querySelector('#status');
const files = document.querySelector('#files');
const disconnect = document.querySelector('#disconnect');

function send(action, index) {
    const bridge = window.webkit?.messageHandlers?.filefly;
    if (!bridge) {
        statusLine.textContent = 'Open FileFly in the iOS app to connect.';
        return;
    }
    document.querySelectorAll('button').forEach(button => button.disabled = true);
    statusLine.textContent = 'Working…';
    bridge.postMessage({ action, index: index ?? -1 });
}

document.querySelectorAll('[data-action]').forEach(button => {
    button.onclick = () => send(button.dataset.action);
});
disconnect.onclick = () => send('disconnect');

// Swift supplies display names only. File paths and credentials stay native.
function render(message, connected, entries, deleting) {
    statusLine.textContent = message;
    disconnect.hidden = !connected;
    files.replaceChildren();
    entries.forEach(({ name, folder }, index) => {
        const row = document.createElement('li');
        if (deleting && !folder) {
            const button = document.createElement('button');
            button.textContent = name;
            button.onclick = () => send('trash', index);
            row.append(button);
        } else {
            row.textContent = name + (folder ? '/' : '');
        }
        files.append(row);
    });
    document.querySelectorAll('button').forEach(button => button.disabled = false);
}
