/* This bridge is built into Scratch GUI's playground by prepare-scratch.sh. */
const vscode = typeof acquireVsCodeApi === 'function' ? acquireVsCodeApi() : null;
let vm = null;
let loading = false;
let loaded = false;

if (vscode) {
    window.sudoScratchSave = () => vscode.postMessage({command: 'userSave'});
    window.sudoScratchReady = scratchVm => {
        if (vm) return;
        vm = scratchVm;
        vm.on('PROJECT_CHANGED', () => {
            if (loaded && !loading) vscode.postMessage({command: 'dirty'});
        });
        vscode.postMessage({command: 'ready'});
    };

    window.addEventListener('message', async event => {
        const message = event.data;
        if (!vm || !message || typeof message.command !== 'string') return;
        try {
            if (message.command === 'load') {
                loading = true;
                loaded = false;
                const binary = atob(message.data);
                const bytes = new Uint8Array(binary.length);
                for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
                await vm.loadProject(bytes.buffer);
                loaded = true;
                vscode.postMessage({command: 'loaded'});
            } else if (message.command === 'save' && loaded) {
                const blob = await vm.saveProjectSb3();
                const bytes = new Uint8Array(await blob.arrayBuffer());
                let binary = '';
                for (let i = 0; i < bytes.length; i += 32768) {
                    binary += String.fromCharCode(...bytes.subarray(i, i + 32768));
                }
                vscode.postMessage({command: 'saved', data: btoa(binary), id: message.id});
            }
        } catch (error) {
            vscode.postMessage({command: 'error', message: String(error), id: message.id});
        } finally {
            if (message.command === 'load') loading = false;
        }
    });
}
