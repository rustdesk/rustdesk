// Private to wf_cliprdr.c. A single STA owns the object, streams and read callbacks.
typedef struct
{
	const WCHAR *name;
	UINT64 size;
	UINT64 modified;
	BOOL directory;
} DropEntry;

typedef struct
{
	UINT64 offset;
	UINT32 index;
	UINT32 length;
} DropRange;

typedef struct
{
	POINT point;
	UINT32 count;
	const DropEntry *entries;
	void *reader;
	BOOL (*cancelled)(const void *);
	BOOL (*read)(void *, const DropRange *, const BYTE **);
} DropOffer;

typedef struct
{
	CliprdrClientContext context;
	wfClipboard clipboard;
	const DropOffer *offer;
	FILEGROUPDESCRIPTORW *group;
	UINT32 bytes;
	BOOL failed;
} DropFiles;

typedef struct
{
	IDropSource source;
	LONG refs;
	const DropOffer *offer;
	HWND view;
	BOOL feedback;
} DropSource;

static HRESULT STDMETHODCALLTYPE drop_query(IDropSource *source, REFIID iid, void **result)
{
	if (!result)
		return E_POINTER;
	*result = NULL;
	if (!IsEqualIID(iid, &IID_IUnknown) && !IsEqualIID(iid, &IID_IDropSource))
		return E_NOINTERFACE;
	*result = source;
	IDropSource_AddRef(source);
	return S_OK;
}

static ULONG STDMETHODCALLTYPE drop_add_ref(IDropSource *source)
{
	return InterlockedIncrement(&((DropSource *)source)->refs);
}

static ULONG STDMETHODCALLTYPE drop_release(IDropSource *source)
{
	return InterlockedDecrement(&((DropSource *)source)->refs);
}

static HWND drop_shell_view(POINT point)
{
	HWND window = WindowFromPoint(point);
	while (window)
	{
		WCHAR name[MAX_PATH];
		if (GetClassNameW(window, name, ARRAYSIZE(name)) && !wcscmp(name, L"SHELLDLL_DefView"))
			return window;
		window = GetAncestor(window, GA_PARENT);
	}
	return NULL;
}

static HRESULT STDMETHODCALLTYPE drop_continue(IDropSource *source, BOOL escape, DWORD keys)
{
	DropSource *drag = (DropSource *)source;
	POINT point;
	const DropOffer *offer = drag->offer;
	if (escape || offer->cancelled(offer->reader) ||
		(keys & (MK_RBUTTON | MK_MBUTTON)) || GetAsyncKeyState(VK_LBUTTON) < 0 ||
		!GetCursorPos(&point) || point.x != offer->point.x || point.y != offer->point.y ||
		drop_shell_view(point) != drag->view)
		return DRAGDROP_S_CANCEL;
	return drag->feedback ? DRAGDROP_S_DROP : S_OK;
}

static HRESULT STDMETHODCALLTYPE drop_feedback(IDropSource *source, DWORD effect)
{
	DropSource *drag = (DropSource *)source;
	if (!drag->feedback)
	{
		// The physical release happened on the controller. Only wake our own OLE capture.
		HWND capture = GetCapture();
		POINT point = drag->offer->point;
		drag->feedback = TRUE;
		if (!capture || !ScreenToClient(capture, &point) ||
			!PostMessageW(capture, WM_LBUTTONUP, 0, MAKELPARAM(point.x, point.y)))
			return E_FAIL;
	}
	return DRAGDROP_S_USEDEFAULTCURSORS;
}

static HRESULT drop_at_point(IDataObject *object, const DropOffer *offer)
{
	static IDropSourceVtbl methods = {
		drop_query, drop_add_ref, drop_release, drop_continue, drop_feedback
	};
	DropSource drag = { 0 };
	POINT point = offer->point;
	DWORD effect = DROPEFFECT_NONE;
	HRESULT result;
	drag.source.lpVtbl = &methods;
	drag.refs = 1;
	drag.offer = offer;
	if (offer->cancelled(offer->reader))
		return DRAGDROP_S_CANCEL;
	drag.view = drop_shell_view(point);
	if (!drag.view)
		return DV_E_DVTARGETDEVICE;
	if (GetAsyncKeyState(VK_LBUTTON) < 0 || GetAsyncKeyState(VK_RBUTTON) < 0)
		return DRAGDROP_S_CANCEL;
	if (!SetCursorPos(point.x, point.y) ||
		!PostThreadMessageW(GetCurrentThreadId(), WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(point.x, point.y)))
		return E_FAIL;
	result = DoDragDrop(object, &drag.source, DROPEFFECT_COPY, &effect);
	if (result == DRAGDROP_S_DROP && !(effect & DROPEFFECT_COPY))
		return DV_E_DVTARGETDEVICE;
	return result;
}

static HRESULT drop_descriptors(DropFiles *files)
{
	const DropOffer *offer = files->offer;
	if (!offer->count || offer->count > WF_CLIPRDR_MAX_STREAMS)
		return E_INVALIDARG;
	files->bytes = FIELD_OFFSET(FILEGROUPDESCRIPTORW, fgd) + offer->count * sizeof(FILEDESCRIPTORW);
	files->group = calloc(1, files->bytes);
	if (!files->group)
		return E_OUTOFMEMORY;
	files->group->cItems = offer->count;
	for (UINT i = 0; i < offer->count; ++i)
	{
		const DropEntry *entry = &offer->entries[i];
		FILEDESCRIPTORW *fd = &files->group->fgd[i];
		if (!wf_cliprdr_file_descriptor_name_valid(entry->name) ||
			FAILED(StringCchCopyW(fd->cFileName, ARRAYSIZE(fd->cFileName), entry->name)))
			return E_INVALIDARG;
		fd->dwFlags = FD_ATTRIBUTES | FD_PROGRESSUI;
		fd->dwFileAttributes = entry->directory ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
		if (!entry->directory)
		{
			ULARGE_INTEGER size;
			size.QuadPart = entry->size;
			fd->dwFlags |= FD_FILESIZE;
			fd->nFileSizeHigh = size.HighPart;
			fd->nFileSizeLow = size.LowPart;
		}
		if (entry->modified)
		{
			fd->dwFlags |= FD_WRITESTIME;
			CopyMemory(&fd->ftLastWriteTime, &entry->modified, sizeof(FILETIME));
		}
	}
	return S_OK;
}

static UINT drop_manifest(CliprdrClientContext *context, const CLIPRDR_FORMAT_DATA_REQUEST *request)
{
	DropFiles *files = (DropFiles *)context;
	CLIPRDR_FORMAT_DATA_RESPONSE reply = { 0 };
	if (files->offer->cancelled(files->offer->reader))
		return ERROR_CANCELLED;
	reply.connID = request->connID;
	reply.msgFlags = CB_RESPONSE_OK;
	reply.dataLen = files->bytes;
	reply.requestedFormatData = (const BYTE *)files->group;
	return wf_cliprdr_server_format_data_response(context, &reply);
}

static UINT drop_read(CliprdrClientContext *context, const CLIPRDR_FILE_CONTENTS_REQUEST *request)
{
	DropFiles *files = (DropFiles *)context;
	const DropOffer *offer = files->offer;
	CLIPRDR_FILE_CONTENTS_RESPONSE reply = { 0 };
	ULARGE_INTEGER offset;
	DropRange range;
	UINT64 size;
	if (files->failed || request->dwFlags != FILECONTENTS_RANGE ||
		request->listIndex >= offer->count || request->cbRequested > WF_CLIPRDR_MAX_RANGE_READ)
		return ERROR_INVALID_DATA;
	range.index = request->listIndex;
	offset.LowPart = request->nPositionLow;
	offset.HighPart = request->nPositionHigh;
	range.offset = offset.QuadPart;
	size = offer->entries[range.index].size;
	if (range.offset >= size)
		return ERROR_INVALID_DATA;
	range.length = (UINT32)min(size - range.offset, request->cbRequested);
	if (!offer->read(offer->reader, &range, &reply.requestedData))
	{
		files->failed = TRUE;
		return ERROR_READ_FAULT;
	}
	reply.connID = request->connID;
	reply.streamId = request->streamId;
	reply.msgFlags = CB_RESPONSE_OK;
	reply.cbRequested = range.length;
	return wf_cliprdr_server_file_contents_response(context, &reply);
}

HRESULT wf_drop_files(const DropOffer *offer)
{
	DropFiles files = { 0 };
	IDataObject *object = NULL;
	UINT32 connection = 1; // Private context, never routed to a clipboard connection.
	HRESULT result = OleInitialize(NULL);
	if (FAILED(result))
		return result;
	files.offer = offer;
	files.context.Custom = &files.clipboard;
	files.context.ClientFormatDataRequest = drop_manifest;
	files.context.ClientFileContentsRequest = drop_read;
	// Both callbacks supply their responses synchronously.
	files.context.ResponseWaitTimeoutSecs = 1;
	files.clipboard.context = &files.context;
	files.clipboard.copied = TRUE;
	files.clipboard.formatDataRespEvent = CreateEvent(NULL, TRUE, FALSE, NULL);
	files.clipboard.req_fevent = CreateEvent(NULL, TRUE, FALSE, NULL);
	result = drop_descriptors(&files);
	if (SUCCEEDED(result))
	{
		if (!files.clipboard.formatDataRespEvent || !files.clipboard.req_fevent ||
			!wf_create_file_obj(&connection, &files.clipboard, &object))
			result = E_OUTOFMEMORY;
		else
			result = drop_at_point(object, offer);
	}
	wf_destroy_file_obj(object);
	OleUninitialize();
	if (files.clipboard.req_fevent)
		CloseHandle(files.clipboard.req_fevent);
	if (files.clipboard.formatDataRespEvent)
		CloseHandle(files.clipboard.formatDataRespEvent);
	free(files.group);
	free(files.clipboard.req_fdata);
	return files.failed ? STG_E_READFAULT : result;
}
