// to-do: TOO MANY compilation warnings. Fix them.

/**
 * FreeRDP: A Remote Desktop Protocol Implementation
 * Windows Clipboard Redirection
 *
 * Copyright 2012 Jason Champion
 * Copyright 2014 Marc-Andre Moreau <marcandre.moreau@gmail.com>
 * Copyright 2015 Thincast Technologies GmbH
 * Copyright 2015 DI (FH) Martin Haimberger <martin.haimberger@thincast.com>
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

#define CINTERFACE
#define COBJMACROS

#include <ole2.h>
#include <stdint.h>
#include <shlobj.h>
#include <wchar.h>
#include <windows.h>
#include <winuser.h>
#include <tchar.h>

#include <strsafe.h>
#include <stdio.h>
#include <stdarg.h>

#include <windef.h>
#include <exdisp.h>
#include <shobjidl.h>

#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "uuid.lib")
#pragma comment(lib, "advapi32.lib")

#include "../cliprdr.h"

#define CLIPRDR_SVC_CHANNEL_NAME "cliprdr"

/* Maximum number of clipboard streams accepted from a remote peer (integer overflow / DoS guard) */
#define WF_CLIPRDR_MAX_STREAMS 16384
/* Registered clipboard formats use IDs 0xC000 through 0xFFFF.
 * https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-registerclipboardformatw */
#define WF_CLIPRDR_MAX_FORMATS 0x4000u
/* Registered format names are string atoms; cap the converted WCHAR name.
 * https://learn.microsoft.com/en-us/windows/win32/dataxchg/about-atom-tables */
#define WF_CLIPRDR_MAX_FORMAT_NAME_WCHARS 255u
/* Bound the peer-provided UTF-8 scan separately from the converted Windows name. */
#define WF_CLIPRDR_MAX_FORMAT_NAME_UTF8_BYTES (WF_CLIPRDR_MAX_FORMAT_NAME_WCHARS * 4u)
/* File clipboard redirection always advertises the descriptor and contents formats. */
#define WF_CLIPRDR_FILE_FORMAT_COUNT 2u
#define WF_CLIPRDR_COM_LPT_PREFIX_LENGTH 3u
/* File lists kept after they were sent, so a transfer still in flight keeps reading its own
 * files after a later copy or paste replaces them. */
#define WF_CLIPRDR_SERVED_FILE_LISTS 4u
/* Largest range served in one request, here and by the unix file server (MAX_RANGE_READ in
 * serv_files.rs). Larger IStream reads are split into requests of this size. */
#define WF_CLIPRDR_MAX_RANGE_READ (16u * 1024u * 1024u)
static const WCHAR WF_CLIPRDR_SUPERSCRIPT_DIGITS[] = L"\x00B9\x00B2\x00B3";
static const WCHAR WF_CLIPRDR_INVALID_FILE_NAME_CHARS[] = L"<>:\"|?*";

BOOL wf_cliprdr_format_data_size_valid(SIZE_T size)
{
	return size <= UINT32_MAX;
}

/* Validates the remote descriptor array size after cItems has been read safely. */
static BOOL wf_cliprdr_file_group_descriptor_size_valid(SIZE_T size, UINT count)
{
	SIZE_T header_size = offsetof(FILEGROUPDESCRIPTORW, fgd);
	SIZE_T descriptors_size;

	if (count == 0 || count > WF_CLIPRDR_MAX_STREAMS)
		return FALSE;

	if (size < header_size)
		return FALSE;

	if ((SIZE_T)count > (((SIZE_T)-1) - header_size) / sizeof(FILEDESCRIPTORW))
		return FALSE;

	descriptors_size = header_size + (SIZE_T)count * sizeof(FILEDESCRIPTORW);
	return size >= descriptors_size;
}

static BOOL wf_cliprdr_file_name_equals(const WCHAR *component, SIZE_T length,
										const WCHAR *expected)
{
	SIZE_T expected_length = wcslen(expected);
	SIZE_T i;

	if (length != expected_length)
		return FALSE;
	for (i = 0; i < length; i++)
	{
		WCHAR value = component[i];
		if (value >= L'a' && value <= L'z')
			value -= L'a' - L'A';
		if (value != expected[i])
			return FALSE;
	}
	return TRUE;
}

/* Windows reserves COM/LPT followed by ASCII 1-9 or superscript 1, 2, and 3.
 * https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file */
static BOOL wf_cliprdr_file_name_numbered_device(const WCHAR *component, SIZE_T length)
{
	SIZE_T prefix_length = WF_CLIPRDR_COM_LPT_PREFIX_LENGTH;
	return length == prefix_length + 1 &&
		   (wf_cliprdr_file_name_equals(component, prefix_length, L"COM") ||
			wf_cliprdr_file_name_equals(component, prefix_length, L"LPT")) &&
		   ((component[prefix_length] >= L'1' && component[prefix_length] <= L'9') ||
			wcschr(WF_CLIPRDR_SUPERSCRIPT_DIGITS, component[prefix_length]) != NULL);
}

/* CON/PRN/AUX/NUL/COM/LPT remain reserved when followed by an extension, so
 * compare their portion before the first dot.
 * https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file
 * CONIN$/CONOUT$ console device names:
 * https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew#consoles
 * CLOCK$ reserved device name:
 * https://learn.microsoft.com/en-us/biztalk/core/restrictions-when-configuring-the-file-adapter */
static BOOL wf_cliprdr_file_name_reserved_device(const WCHAR *component, SIZE_T length)
{
	const WCHAR *dot = wmemchr(component, L'.', length);
	SIZE_T base_length = dot ? (SIZE_T)(dot - component) : length;
	return wf_cliprdr_file_name_equals(component, length, L"CONIN$") ||
		   wf_cliprdr_file_name_equals(component, length, L"CONOUT$") ||
		   wf_cliprdr_file_name_equals(component, length, L"CLOCK$") ||
		   wf_cliprdr_file_name_equals(component, base_length, L"CON") ||
		   wf_cliprdr_file_name_equals(component, base_length, L"PRN") ||
		   wf_cliprdr_file_name_equals(component, base_length, L"AUX") ||
		   wf_cliprdr_file_name_equals(component, base_length, L"NUL") ||
		   wf_cliprdr_file_name_numbered_device(component, base_length);
}

static BOOL wf_cliprdr_file_name_component_valid(const WCHAR *component, SIZE_T length)
{
	SIZE_T i;

	/* Windows removes leading/trailing ASCII spaces and trailing periods.
	 * Reject them so a validated remote name cannot become a different local name.
	 * https://learn.microsoft.com/en-us/troubleshoot/windows-client/shell-experience/file-folder-name-whitespace-characters */
	if (length == 0 || component[0] == L' ' || component[length - 1] == L'.' ||
		component[length - 1] == L' ')
		return FALSE;
	/* Path separators are parsed by the caller; reject other Win32-reserved
	 * punctuation and control characters here.
	 * https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file */
	for (i = 0; i < length; i++)
	{
		if (component[i] < L' ' ||
			wcschr(WF_CLIPRDR_INVALID_FILE_NAME_CHARS, component[i]) != NULL)
			return FALSE;
	}
	return !wf_cliprdr_file_name_reserved_device(component, length);
}

BOOL wf_cliprdr_file_descriptor_name_valid(const WCHAR *name)
{
	SIZE_T component_start = 0;
	SIZE_T i;

	if (!name || name[0] == L'\\' || name[0] == L'/')
		return FALSE;

	/* FILEDESCRIPTORW::cFileName is WCHAR[MAX_PATH]; reject names without a
	 * terminator within that fixed field. */
	for (i = 0; i < MAX_PATH; i++)
	{
		WCHAR value = name[i];
		if (value != L'\0' && value != L'\\' && value != L'/')
			continue;
		if (!wf_cliprdr_file_name_component_valid(&name[component_start], i - component_start))
			return FALSE;
		if (value == L'\0')
			return TRUE;
		component_start = i + 1;
	}

	return FALSE;
}

static BOOL wf_cliprdr_file_group_descriptor_names_valid(
	const FILEGROUPDESCRIPTORW *group, UINT count)
{
	UINT i;

	for (i = 0; i < count; i++)
	{
		if (!wf_cliprdr_file_descriptor_name_valid(group->fgd[i].cFileName))
			return FALSE;
	}

	return TRUE;
}

static BOOL wf_cliprdr_bounded_strlen(const char *value, size_t max_len, size_t *len)
{
	size_t i;

	if (!value || !len)
		return FALSE;

	for (i = 0; i <= max_len; i++)
	{
		if (value[i] == '\0')
		{
			*len = i;
			return TRUE;
		}
	}

	return FALSE;
}

/* Identifies a file list by its FILEGROUPDESCRIPTORW bytes, which both peers hold, and is
 * carried as FileContentsRequest.clipDataId. FNV-1a, same as `file_list_id()` on unix. */
static UINT32 wf_cliprdr_file_list_id(const BYTE *data, SIZE_T size)
{
	UINT32 id = 2166136261u;
	SIZE_T i;

	for (i = 0; i < size; i++)
	{
		id ^= data[i];
		id *= 16777619u;
	}
	return id;
}

/**
 * Clipboard Formats
 */
#define CB_FORMAT_HTML 0xD010
#define CB_FORMAT_PNG 0xD011
#define CB_FORMAT_JPEG 0xD012
#define CB_FORMAT_GIF 0xD013
#define CB_FORMAT_TEXTURILIST 0xD014
#define CB_FORMAT_GNOMECOPIEDFILES 0xD015
#define CB_FORMAT_MATECOPIEDFILES 0xD016

/* CLIPRDR_HEADER.msgType */
#define CB_MONITOR_READY 0x0001
#define CB_FORMAT_LIST 0x0002
#define CB_FORMAT_LIST_RESPONSE 0x0003
#define CB_FORMAT_DATA_REQUEST 0x0004
#define CB_FORMAT_DATA_RESPONSE 0x0005
#define CB_TEMP_DIRECTORY 0x0006
#define CB_CLIP_CAPS 0x0007
#define CB_FILECONTENTS_REQUEST 0x0008
#define CB_FILECONTENTS_RESPONSE 0x0009
#define CB_LOCK_CLIPDATA 0x000A
#define CB_UNLOCK_CLIPDATA 0x000B

/* CLIPRDR_HEADER.msgFlags */
#define CB_RESPONSE_OK 0x0001
#define CB_RESPONSE_FAIL 0x0002
#define CB_ASCII_NAMES 0x0004

/* CLIPRDR_CAPS_SET.capabilitySetType */
#define CB_CAPSTYPE_GENERAL 0x0001

/* CLIPRDR_GENERAL_CAPABILITY.lengthCapability */
#define CB_CAPSTYPE_GENERAL_LEN 12

/* CLIPRDR_GENERAL_CAPABILITY.version */
#define CB_CAPS_VERSION_1 0x00000001
#define CB_CAPS_VERSION_2 0x00000002

/* CLIPRDR_GENERAL_CAPABILITY.generalFlags */
#define CB_USE_LONG_FORMAT_NAMES 0x00000002
#define CB_STREAM_FILECLIP_ENABLED 0x00000004
#define CB_FILECLIP_NO_FILE_PATHS 0x00000008
#define CB_CAN_LOCK_CLIPDATA 0x00000010
#define CB_HUGE_FILE_SUPPORT_ENABLED 0x00000020

/* File Contents Request Flags */
#define FILECONTENTS_SIZE 0x00000001
#define FILECONTENTS_RANGE 0x00000002

/* Special Clipboard Response Formats */

struct _CLIPRDR_MFPICT
{
	UINT32 mappingMode;
	UINT32 xExt;
	UINT32 yExt;
	UINT32 metaFileSize;
	BYTE *metaFileData;
};
typedef struct _CLIPRDR_MFPICT CLIPRDR_MFPICT;

struct _FORMAT_IDS
{
	UINT32 connID;
	UINT32 size;
	UINT32 *formats;
};
typedef struct _FORMAT_IDS FORMAT_IDS;

/* File Contents Request Flags */
#define FILECONTENTS_SIZE 0x00000001
#define FILECONTENTS_RANGE 0x00000002

#define CHANNEL_RC_OK 0
#define CHANNEL_RC_ALREADY_INITIALIZED 1
#define CHANNEL_RC_NOT_INITIALIZED 2
#define CHANNEL_RC_ALREADY_CONNECTED 3
#define CHANNEL_RC_NOT_CONNECTED 4
#define CHANNEL_RC_TOO_MANY_CHANNELS 5
#define CHANNEL_RC_BAD_CHANNEL 6
#define CHANNEL_RC_BAD_CHANNEL_HANDLE 7
#define CHANNEL_RC_NO_BUFFER 8
#define CHANNEL_RC_BAD_INIT_HANDLE 9
#define CHANNEL_RC_NOT_OPEN 10
#define CHANNEL_RC_BAD_PROC 11
#define CHANNEL_RC_NO_MEMORY 12
#define CHANNEL_RC_UNKNOWN_CHANNEL_NAME 13
#define CHANNEL_RC_ALREADY_OPEN 14
#define CHANNEL_RC_NOT_IN_VIRTUALCHANNELENTRY 15
#define CHANNEL_RC_NULL_DATA 16
#define CHANNEL_RC_ZERO_LENGTH 17
#define CHANNEL_RC_INVALID_INSTANCE 18
#define CHANNEL_RC_UNSUPPORTED_VERSION 19
#define CHANNEL_RC_INITIALIZATION_ERROR 20

#define TAG "windows"

#ifdef WITH_DEBUG_CLIPRDR
#define DEBUG_CLIPRDR(fmt, ...)                                                                  \
	fprintf(stderr, "DEBUG %s[%d] %s() " fmt "\n", __FILE__, __LINE__, __func__, ##__VA_ARGS__); \
	fflush(stderr)
#else
#define DEBUG_CLIPRDR(fmt, ...) \
	do                          \
	{                           \
	} while (0)
#endif

typedef BOOL(WINAPI *fnAddClipboardFormatListener)(HWND hwnd);
typedef BOOL(WINAPI *fnRemoveClipboardFormatListener)(HWND hwnd);
typedef BOOL(WINAPI *fnGetUpdatedClipboardFormats)(PUINT lpuiFormats, UINT cFormats,
												   PUINT pcFormatsOut);

struct format_mapping
{
	UINT32 remote_format_id;
	UINT32 local_format_id;
	WCHAR *name;
};
typedef struct format_mapping formatMapping;

struct _CliprdrEnumFORMATETC
{
	IEnumFORMATETC iEnumFORMATETC;

	LONG m_lRefCount;
	LONG m_nIndex;
	LONG m_nNumFormats;
	FORMATETC *m_pFormatEtc;
};
typedef struct _CliprdrEnumFORMATETC CliprdrEnumFORMATETC;

struct _CliprdrStream
{
	IStream iStream;

	LONG m_lRefCount;
	ULONG m_lIndex;
	ULARGE_INTEGER m_lSize;
	ULARGE_INTEGER m_lOffset;
	FILEDESCRIPTORW m_Dsc;
	void *m_pData;
	UINT32 m_connID;
	UINT32 m_streamId;   // unique CLIPRDR streamId; avoids leaking a heap pointer
	UINT32 m_clipDataId; // id of the file list this stream was created from
};
typedef struct _CliprdrStream CliprdrStream;

struct _CliprdrDataObject
{
	IDataObject iDataObject;

	LONG m_lRefCount;
	FORMATETC *m_pFormatEtc;
	STGMEDIUM *m_pStgMedium;
	ULONG m_nNumFormats;
	ULONG m_nStreams;
	IStream **m_pStream;
	void *m_pData;
	DWORD m_processID;
	UINT32 m_connID;
};
typedef struct _CliprdrDataObject CliprdrDataObject;

struct wf_served_file_list
{
	UINT32 id;
	UINT32 *connIDs; // connections the list was sent to
	size_t nConnIDs;
	UINT64 last_served; // served_file_list_seq when last sent; the lowest is evicted first
	size_t nFiles;
	size_t first_file_index;
	WCHAR **file_names;
	UINT64 *file_sizes;
	BYTE *descriptors; // the FILEGROUPDESCRIPTORW sent, nonce included
	SIZE_T descriptorsSize;
};
typedef struct wf_served_file_list wfServedFileList;

struct wf_clipboard
{
	// wfContext* wfc;
	// rdpChannels* channels;
	CliprdrClientContext *context;

	BOOL sync;
	UINT32 capabilities;

	// This flag is not really needed,
	// but we can use it to double confirm that files can only be pasted after `Ctrl+C`.
	// Not sure `is_file_descriptor_from_remote()` is engough to check all cases on all Windows.
	BOOL copied;

	size_t map_size;
	size_t map_capacity;
	formatMapping *format_mappings;
	/* Protects map replacement by Tokio callbacks against clipboard STA readers.
	 * ContextSend serializes callback processing, so callback-local reads need no lock. */
	SRWLOCK format_map_lock;

	UINT32 requestedFormatId;

	HWND hwnd;
	HANDLE hmem;
	SIZE_T hmem_data_len;
	HANDLE thread;
	HANDLE formatDataRespEvent;
	BOOL formatDataRespReceived;
	/* Only the pending request may publish hmem; the STA owns it after the response. */
	SRWLOCK format_data_lock;
	BOOL format_data_pending;
	UINT32 format_data_conn_id;

	LPDATAOBJECT data_obj;
	HANDLE data_obj_mutex;
	/* Set by a format list carrying RUSTDESK_DRAG_DROP_FORMAT_NAME, cleared once the
	 * drag and drop for it has been started. Only touched on the STA and under
	 * format_map_lock in wf_cliprdr_server_format_list. */
	volatile LONG drag_drop_pending;
	/* Set while answering a drag-out request: the extra format name appended to
	 * the next file format list we send. Only touched on the STA. */
	char *drag_out_marker;

	ULONG req_fsize;
	char *req_fdata;
	HANDLE req_fevent;
	BOOL req_f_received;
	UINT32 req_f_conn_id_expected;     // connID of the outstanding request
	UINT32 req_f_stream_id_expected;   // streamId of the outstanding request; responses for another are dropped
	ULONG req_fsize_expected;           // maximum response size of the outstanding request
	LONG req_f_stream_id_seq;          // source of unique per-stream ids

	size_t nFiles;
	size_t file_array_size;
	WCHAR **file_names;
	size_t first_file_index;
	FILEDESCRIPTORW **fileDescriptor;
	DWORD file_list_seq;   // clipboard sequence number the file list was read at
	UINT32 file_list_id;   // wf_cliprdr_file_list_id() of the file list, 0 while none is valid
	wfServedFileList served_file_lists[WF_CLIPRDR_SERVED_FILE_LISTS];
	UINT64 served_file_list_seq;

	BOOL legacyApi;
	HMODULE hUser32;
	HWND hWndNextViewer;
	fnAddClipboardFormatListener AddClipboardFormatListener;
	fnRemoveClipboardFormatListener RemoveClipboardFormatListener;
	fnGetUpdatedClipboardFormats GetUpdatedClipboardFormats;
};
typedef struct wf_clipboard wfClipboard;

#define WM_CLIPRDR_MESSAGE (WM_USER + 156)
#define OLE_SETCLIPBOARD 1
#define DELAYED_RENDERING 2
#define OLE_EMPTYCLIPBOARD 3
/* Start a native drag and drop of the current file data object at the cursor. */
#define OLE_DODRAGDROP 4

/* Format name the peer appends to a file format list when the files were dropped
 * onto the remote view. Must match DRAG_DROP_FORMAT_NAME in src/clipboard_file.rs. */
#define RUSTDESK_DRAG_DROP_FORMAT_NAME "RustDeskDragDrop"
/* Drag out (Windows -> peer). The peer sends a format list holding only
 * RUSTDESK_DRAG_OUT_REQUEST_NAME when a drag leaves its remote view; we answer
 * with the dragged files on the clipboard plus a RUSTDESK_DRAG_OUT_PREFIX format
 * whose name lists them. Must match src/clipboard_file.rs and the macOS side. */
#define OLE_DRAGOUT 5
#define RUSTDESK_DRAG_OUT_REQUEST_NAME "RustDeskDragOutRequest"
#define RUSTDESK_DRAG_OUT_PREFIX "RustDeskDragOut\n"
#define RUSTDESK_DRAG_OUT_FORMAT_ID 0x7DD1
#define RUSTDESK_DRAG_OUT_MAX_NAME 8000

BOOL wf_cliprdr_init(wfClipboard *clipboard, CliprdrClientContext *cliprdr);
BOOL wf_cliprdr_uninit(wfClipboard *clipboard, CliprdrClientContext *cliprdr);
BOOL wf_do_empty_cliprdr(wfClipboard *clipboard, UINT32 connID);
static BOOL wf_empty_cliprdr_on_sta(wfClipboard *clipboard_ctx, UINT32 connID);

static BOOL wf_create_file_obj(UINT32 *connID, wfClipboard *clipboard, IDataObject **ppDataObject);
static void wf_destroy_file_obj(IDataObject *instance);
static UINT32 get_remote_format_id(wfClipboard *clipboard, UINT32 local_format);
static UINT cliprdr_send_data_request(UINT32 connID, wfClipboard *clipboard, UINT32 format);
static UINT cliprdr_send_lock(wfClipboard *clipboard);
static UINT cliprdr_send_unlock(wfClipboard *clipboard);
static UINT cliprdr_send_request_filecontents(wfClipboard *clipboard, UINT32 connID, UINT32 streamId,
											  UINT32 clipDataId, ULONG index, UINT32 flag,
											  DWORD positionhigh, DWORD positionlow, ULONG request);

static BOOL is_file_descriptor_from_remote();
static BOOL is_set_by_instance(wfClipboard *clipboard);

static void CliprdrDataObject_Delete(CliprdrDataObject *instance);

static HRESULT CliprdrEnumFORMATETC_New(ULONG nFormats, FORMATETC *pFormatEtc,
										CliprdrEnumFORMATETC **ppInstance);
static void CliprdrEnumFORMATETC_Delete(CliprdrEnumFORMATETC *instance);

static void CliprdrStream_Delete(CliprdrStream *instance);
static HRESULT wf_cliprdr_stream_read_split(IStream *This, BYTE *pv, ULONG cb, ULONG *pcbRead);

static BOOL try_open_clipboard(HWND hwnd)
{
	size_t x;
	for (x = 0; x < 10; x++)
	{
		if (OpenClipboard(hwnd))
			return TRUE;
		Sleep(10);
	}
	return FALSE;
}

/**
 * IStream
 */

static HRESULT STDMETHODCALLTYPE CliprdrStream_QueryInterface(IStream *This, REFIID riid,
															  void **ppvObject)
{
	if (ppvObject == NULL)
		return E_INVALIDARG;

	if (IsEqualIID(riid, &IID_IStream) || IsEqualIID(riid, &IID_IUnknown))
	{
		IStream_AddRef(This);
		*ppvObject = This;
		return S_OK;
	}
	else
	{
		*ppvObject = 0;
		return E_NOINTERFACE;
	}
}

static ULONG STDMETHODCALLTYPE CliprdrStream_AddRef(IStream *This)
{
	CliprdrStream *instance = (CliprdrStream *)This;

	if (!instance)
		return 0;

	return InterlockedIncrement(&instance->m_lRefCount);
}

static ULONG STDMETHODCALLTYPE CliprdrStream_Release(IStream *This)
{
	LONG count;
	CliprdrStream *instance = (CliprdrStream *)This;

	if (!instance)
		return 0;

	count = InterlockedDecrement(&instance->m_lRefCount);

	if (count == 0)
	{
		CliprdrStream_Delete(instance);
		return 0;
	}
	else
	{
		return count;
	}
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Read(IStream *This, void *pv, ULONG cb,
													ULONG *pcbRead)
{
	UINT ret;
	CliprdrStream *instance = (CliprdrStream *)This;
	wfClipboard *clipboard;

	if (!pv || !pcbRead || !instance)
		return E_INVALIDARG;

	clipboard = (wfClipboard *)instance->m_pData;
	if (!clipboard)
		return E_UNEXPECTED;

	*pcbRead = 0;

	if (instance->m_lOffset.QuadPart >= instance->m_lSize.QuadPart)
		return S_FALSE;

	if (cb > WF_CLIPRDR_MAX_RANGE_READ)
		return wf_cliprdr_stream_read_split(This, (BYTE *)pv, cb, pcbRead);

	ret = cliprdr_send_request_filecontents(clipboard, instance->m_connID, instance->m_streamId,
											instance->m_clipDataId, instance->m_lIndex,
											FILECONTENTS_RANGE, instance->m_lOffset.HighPart,
											instance->m_lOffset.LowPart, cb);

	if (ret != CHANNEL_RC_OK)
	{
		free(clipboard->req_fdata);
		clipboard->req_fdata = NULL;
		return E_FAIL;
	}

	if (clipboard->req_fsize > cb)
	{
		free(clipboard->req_fdata);
		clipboard->req_fdata = NULL;
		return STG_E_READFAULT;
	}

	if (clipboard->req_fdata)
	{
		CopyMemory(pv, clipboard->req_fdata, clipboard->req_fsize);
		free(clipboard->req_fdata);
		clipboard->req_fdata = NULL;
	}

	*pcbRead = clipboard->req_fsize;
	// Check overflow, can not be a real case
	if ((instance->m_lOffset.QuadPart + clipboard->req_fsize) < instance->m_lOffset.QuadPart) {
		// It's better to crash to release the explorer.exe
		// This is a critical error, because the explorer is waiting for the data
		// and the m_lOffset is wrong(overflowed)
		return S_FALSE;
	}
	instance->m_lOffset.QuadPart += clipboard->req_fsize;

	if (clipboard->req_fsize < cb)
		return S_FALSE;

	return S_OK;
}

static HRESULT wf_cliprdr_stream_read_split(IStream *This, BYTE *pv, ULONG cb, ULONG *pcbRead)
{
	HRESULT hr = S_OK;
	ULONG total = 0;
	ULONG chunk;
	ULONG n;

	while (total < cb && hr == S_OK)
	{
		chunk = cb - total < WF_CLIPRDR_MAX_RANGE_READ ? cb - total : WF_CLIPRDR_MAX_RANGE_READ;
		n = 0;
		hr = CliprdrStream_Read(This, pv + total, chunk, &n);
		total += n;
	}
	*pcbRead = total;
	if (FAILED(hr))
		return hr;
	return total < cb ? S_FALSE : S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Write(IStream *This, const void *pv, ULONG cb,
													 ULONG *pcbWritten)
{
	(void)This;
	(void)pv;
	(void)cb;
	(void)pcbWritten;
	return STG_E_ACCESSDENIED;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Seek(IStream *This, LARGE_INTEGER dlibMove,
													DWORD dwOrigin, ULARGE_INTEGER *plibNewPosition)
{
	ULONGLONG newoffset;
	CliprdrStream *instance = (CliprdrStream *)This;

	if (!instance)
		return E_INVALIDARG;

	newoffset = instance->m_lOffset.QuadPart;

	switch (dwOrigin)
	{
	case STREAM_SEEK_SET:
		newoffset = dlibMove.QuadPart;
		break;

	case STREAM_SEEK_CUR:
		newoffset += dlibMove.QuadPart;
		break;

	case STREAM_SEEK_END:
		newoffset = instance->m_lSize.QuadPart + dlibMove.QuadPart;
		break;

	default:
		return E_INVALIDARG;
	}

	if (newoffset < 0 || newoffset >= instance->m_lSize.QuadPart)
		return E_FAIL;

	instance->m_lOffset.QuadPart = newoffset;

	if (plibNewPosition)
		plibNewPosition->QuadPart = instance->m_lOffset.QuadPart;

	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_SetSize(IStream *This, ULARGE_INTEGER libNewSize)
{
	(void)This;
	(void)libNewSize;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_CopyTo(IStream *This, IStream *pstm,
													  ULARGE_INTEGER cb, ULARGE_INTEGER *pcbRead,
													  ULARGE_INTEGER *pcbWritten)
{
	(void)This;
	(void)pstm;
	(void)cb;
	(void)pcbRead;
	(void)pcbWritten;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Commit(IStream *This, DWORD grfCommitFlags)
{
	(void)This;
	(void)grfCommitFlags;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Revert(IStream *This)
{
	(void)This;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_LockRegion(IStream *This, ULARGE_INTEGER libOffset,
														  ULARGE_INTEGER cb, DWORD dwLockType)
{
	(void)This;
	(void)libOffset;
	(void)cb;
	(void)dwLockType;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_UnlockRegion(IStream *This, ULARGE_INTEGER libOffset,
															ULARGE_INTEGER cb, DWORD dwLockType)
{
	(void)This;
	(void)libOffset;
	(void)cb;
	(void)dwLockType;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Stat(IStream *This, STATSTG *pstatstg,
													DWORD grfStatFlag)
{
	CliprdrStream *instance = (CliprdrStream *)This;

	if (!instance)
		return E_INVALIDARG;

	if (pstatstg == NULL)
		return STG_E_INVALIDPOINTER;

	ZeroMemory(pstatstg, sizeof(STATSTG));

	switch (grfStatFlag)
	{
	case STATFLAG_DEFAULT:
		return STG_E_INSUFFICIENTMEMORY;

	case STATFLAG_NONAME:
		pstatstg->cbSize.QuadPart = instance->m_lSize.QuadPart;
		pstatstg->grfLocksSupported = LOCK_EXCLUSIVE;
		pstatstg->grfMode = GENERIC_READ;
		pstatstg->grfStateBits = 0;
		pstatstg->type = STGTY_STREAM;
		break;

	case STATFLAG_NOOPEN:
		return STG_E_INVALIDFLAG;

	default:
		return STG_E_INVALIDFLAG;
	}

	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrStream_Clone(IStream *This, IStream **ppstm)
{
	(void)This;
	(void)ppstm;
	return E_NOTIMPL;
}

static CliprdrStream *CliprdrStream_New(UINT32 connID, ULONG index, void *pData, const FILEDESCRIPTORW *dsc,
										UINT32 clipDataId)
{
	IStream *iStream = NULL;
	BOOL success = FALSE;
	BOOL isDir = FALSE;
	CliprdrStream *instance = NULL;
	wfClipboard *clipboard = (wfClipboard *)pData;

	if (!(pData && dsc))
	{
		return NULL;
	}

	instance = (CliprdrStream *)calloc(1, sizeof(CliprdrStream));

	if (instance)
	{
		instance->m_Dsc = *dsc;
		iStream = &instance->iStream;
		iStream->lpVtbl = (IStreamVtbl *)calloc(1, sizeof(IStreamVtbl));

		if (iStream->lpVtbl)
		{
			iStream->lpVtbl->QueryInterface = CliprdrStream_QueryInterface;
			iStream->lpVtbl->AddRef = CliprdrStream_AddRef;
			iStream->lpVtbl->Release = CliprdrStream_Release;
			iStream->lpVtbl->Read = CliprdrStream_Read;
			iStream->lpVtbl->Write = CliprdrStream_Write;
			iStream->lpVtbl->Seek = CliprdrStream_Seek;
			iStream->lpVtbl->SetSize = CliprdrStream_SetSize;
			iStream->lpVtbl->CopyTo = CliprdrStream_CopyTo;
			iStream->lpVtbl->Commit = CliprdrStream_Commit;
			iStream->lpVtbl->Revert = CliprdrStream_Revert;
			iStream->lpVtbl->LockRegion = CliprdrStream_LockRegion;
			iStream->lpVtbl->UnlockRegion = CliprdrStream_UnlockRegion;
			iStream->lpVtbl->Stat = CliprdrStream_Stat;
			iStream->lpVtbl->Clone = CliprdrStream_Clone;
			instance->m_lRefCount = 1;
			instance->m_lIndex = index;
			instance->m_pData = pData;
			instance->m_lOffset.QuadPart = 0;
			instance->m_connID = connID;
			instance->m_streamId = (UINT32)InterlockedIncrement(&clipboard->req_f_stream_id_seq);
			instance->m_clipDataId = clipDataId;

			if (instance->m_Dsc.dwFlags & FD_ATTRIBUTES)
			{
				if (instance->m_Dsc.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
					isDir = TRUE;
			}

			if (((instance->m_Dsc.dwFlags & FD_FILESIZE) == 0) && !isDir)
			{
				/* get content size of this stream */
				if (cliprdr_send_request_filecontents(clipboard, instance->m_connID, instance->m_streamId,
													  instance->m_clipDataId, instance->m_lIndex,
													  FILECONTENTS_SIZE, 0, 0, 8) == CHANNEL_RC_OK)
				{
					success = TRUE;
				}

				if (clipboard->req_fdata != NULL && clipboard->req_fsize >= sizeof(LONGLONG))
				{
					LONGLONG sz = 0;
					CopyMemory(&sz, clipboard->req_fdata, sizeof(sz));
					if (sz < 0)
						success = FALSE;
					else
						instance->m_lSize.QuadPart = sz;
				}
				else
				{
					success = FALSE;
				}
				if (clipboard->req_fdata)
				{
					free(clipboard->req_fdata);
					clipboard->req_fdata = NULL;
				}
			}
			else {
				instance->m_lSize.QuadPart =
				    ((UINT64)instance->m_Dsc.nFileSizeHigh << 32) | instance->m_Dsc.nFileSizeLow;
				success = TRUE;
			}
		}
	}

	if (!success)
	{
		CliprdrStream_Delete(instance);
		instance = NULL;
	}

	return instance;
}

void CliprdrStream_Delete(CliprdrStream *instance)
{
	if (instance)
	{
		free(instance->iStream.lpVtbl);
		instance->iStream.lpVtbl = NULL;
		free(instance);
	}
}

static void wf_cliprdr_release_streams(IStream **streams, ULONG count)
{
	ULONG i;

	if (!streams)
		return;

	for (i = 0; i < count; i++)
	{
		if (streams[i])
			CliprdrStream_Release(streams[i]);
	}

	free(streams);
}

static void wf_cliprdr_reset_streams(CliprdrDataObject *instance)
{
	if (!instance)
		return;

	wf_cliprdr_release_streams(instance->m_pStream, instance->m_nStreams);
	instance->m_pStream = NULL;
	instance->m_nStreams = 0;
}

/* Only call after clipboard->hmem has been locked by GlobalLock. */
static HRESULT wf_cliprdr_fail_locked_file_descriptor_data(wfClipboard *clipboard,
															STGMEDIUM *medium,
															CliprdrDataObject *instance,
															IStream **streams,
															ULONG stream_count,
															HRESULT error)
{
	GlobalUnlock(clipboard->hmem);
	GlobalFree(clipboard->hmem);
	clipboard->hmem = NULL;
	clipboard->hmem_data_len = 0;
	medium->hGlobal = NULL;
	wf_cliprdr_release_streams(streams, stream_count);
	wf_cliprdr_reset_streams(instance);
	return error;
}

/**
 * IDataObject
 */

static LONG cliprdr_lookup_format(CliprdrDataObject *instance, FORMATETC *pFormatEtc)
{
	ULONG i;

	if (!instance || !pFormatEtc)
		return -1;

	for (i = 0; i < instance->m_nNumFormats; i++)
	{
		if ((pFormatEtc->tymed & instance->m_pFormatEtc[i].tymed) &&
			pFormatEtc->cfFormat == instance->m_pFormatEtc[i].cfFormat &&
			pFormatEtc->dwAspect & instance->m_pFormatEtc[i].dwAspect)
		{
			return (LONG)i;
		}
	}

	return -1;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_QueryInterface(IDataObject *This, REFIID riid,
																  void **ppvObject)
{
	(void)This;

	if (!ppvObject)
		return E_INVALIDARG;

	if (IsEqualIID(riid, &IID_IDataObject) || IsEqualIID(riid, &IID_IUnknown))
	{
		IDataObject_AddRef(This);
		*ppvObject = This;
		return S_OK;
	}
	else
	{
		*ppvObject = 0;
		return E_NOINTERFACE;
	}
}

static ULONG STDMETHODCALLTYPE CliprdrDataObject_AddRef(IDataObject *This)
{
	CliprdrDataObject *instance = (CliprdrDataObject *)This;

	if (!instance)
		return E_INVALIDARG;

	return InterlockedIncrement(&instance->m_lRefCount);
}

static ULONG STDMETHODCALLTYPE CliprdrDataObject_Release(IDataObject *This)
{
	LONG count;
	CliprdrDataObject *instance = (CliprdrDataObject *)This;

	if (!instance)
		return E_INVALIDARG;

	count = InterlockedDecrement(&instance->m_lRefCount);

	if (count == 0)
	{
		CliprdrDataObject_Delete(instance);
		return 0;
	}
	else
		return count;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_GetData(IDataObject *This, FORMATETC *pFormatEtc,
														   STGMEDIUM *pMedium)
{
	ULONG i;
	LONG idx;
	CliprdrDataObject *instance = (CliprdrDataObject *)This;
	wfClipboard *clipboard;

	if (!pFormatEtc || !pMedium || !instance)
		return E_INVALIDARG;

	// Not the same process id
	if (instance->m_processID != GetCurrentProcessId())
	{
		return E_INVALIDARG;
	}

	clipboard = (wfClipboard *)instance->m_pData;

	if (!clipboard)
		return E_INVALIDARG;

	// If `Ctrl+C` is not pressed yet, do not handle the file paste, and empty the clipboard.
	if (!clipboard->copied) {
		if (try_open_clipboard(clipboard->hwnd)) {
			EmptyClipboard();
			CloseClipboard();
		}
		return E_UNEXPECTED;
	}

	if ((idx = cliprdr_lookup_format(instance, pFormatEtc)) == -1)
	{
		// empty clipboard here?
		return DV_E_FORMATETC;
	}

	pMedium->tymed = instance->m_pFormatEtc[idx].tymed;
	pMedium->pUnkForRelease = 0;

	if (instance->m_pFormatEtc[idx].cfFormat == RegisterClipboardFormat(CFSTR_FILEDESCRIPTORW))
	{
		// FILEGROUPDESCRIPTOR *dsc;
		FILEGROUPDESCRIPTORW *dsc;
		IStream **streams = NULL;
		UINT stream_count = 0;
		SIZE_T hmem_size;
		UINT32 clipDataId;
		// DWORD remote_format_id = get_remote_format_id(clipboard, instance->m_pFormatEtc[idx].cfFormat);
		// FIXME: origin code may be failed here???
		if (cliprdr_send_data_request(instance->m_connID, clipboard, instance->m_pFormatEtc[idx].cfFormat) != 0)
		{
			return E_UNEXPECTED;
		}
		if (!clipboard->hmem)
		{
			return E_UNEXPECTED;
		}

		pMedium->hGlobal = clipboard->hmem; /* points to a FILEGROUPDESCRIPTOR structure */
		/* GlobalLock returns a pointer to the first byte of the memory block,
		 * in which is a FILEGROUPDESCRIPTOR structure, whose first UINT member
		 * is the number of FILEDESCRIPTOR's */
		// dsc = (FILEGROUPDESCRIPTOR *)GlobalLock(clipboard->hmem);
		dsc = (FILEGROUPDESCRIPTORW *)GlobalLock(clipboard->hmem);
		if (!dsc)
		{
			pMedium->hGlobal = NULL;
			GlobalFree(clipboard->hmem);
			clipboard->hmem = NULL;
			clipboard->hmem_data_len = 0;
			wf_cliprdr_reset_streams(instance);
			return E_UNEXPECTED;
		}

		hmem_size = clipboard->hmem_data_len;
		/* cItems is remote-controlled; verify the fixed header exists before reading it. */
		if (hmem_size < offsetof(FILEGROUPDESCRIPTORW, fgd))
			return wf_cliprdr_fail_locked_file_descriptor_data(
			    clipboard, pMedium, instance, NULL, 0, E_UNEXPECTED);

		stream_count = dsc->cItems;
		if (!wf_cliprdr_file_group_descriptor_size_valid(hmem_size, stream_count))
			return wf_cliprdr_fail_locked_file_descriptor_data(
			    clipboard, pMedium, instance, NULL, 0, E_UNEXPECTED);
		if (!wf_cliprdr_file_group_descriptor_names_valid(dsc, stream_count))
			return wf_cliprdr_fail_locked_file_descriptor_data(
			    clipboard, pMedium, instance, NULL, 0, E_UNEXPECTED);

		streams = (IStream **)calloc(stream_count, sizeof(IStream *));
		if (!streams)
			return wf_cliprdr_fail_locked_file_descriptor_data(
			    clipboard, pMedium, instance, NULL, 0, E_OUTOFMEMORY);

		clipDataId = wf_cliprdr_file_list_id((const BYTE *)dsc, hmem_size);
		for (i = 0; i < stream_count; i++)
		{
			streams[i] = (IStream *)CliprdrStream_New(instance->m_connID, i, clipboard,
													  &dsc->fgd[i], clipDataId);
			if (!streams[i])
			{
				return wf_cliprdr_fail_locked_file_descriptor_data(
				    clipboard, pMedium, instance, streams, i, E_OUTOFMEMORY);
			}
		}

		GlobalUnlock(clipboard->hmem);
		wf_cliprdr_reset_streams(instance);
		instance->m_pStream = streams;
		instance->m_nStreams = stream_count;
		/* pUnkForRelease is NULL, so the caller now owns hGlobal. */
		clipboard->hmem = NULL;
		clipboard->hmem_data_len = 0;
		return S_OK;
	}
	else if (instance->m_pFormatEtc[idx].cfFormat == RegisterClipboardFormat(CFSTR_FILECONTENTS))
	{
		if ((pFormatEtc->lindex >= 0) && ((ULONG)pFormatEtc->lindex < instance->m_nStreams))
		{
			pMedium->pstm = instance->m_pStream[pFormatEtc->lindex];
			IDataObject_AddRef(instance->m_pStream[pFormatEtc->lindex]);
		}
		else
			return E_INVALIDARG;
	}
	else
		return E_UNEXPECTED;

	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_GetDataHere(IDataObject *This,
															   FORMATETC *pformatetc,
															   STGMEDIUM *pmedium)
{
	(void)This;
	(void)pformatetc;
	(void)pmedium;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_QueryGetData(IDataObject *This,
																FORMATETC *pformatetc)
{
	CliprdrDataObject *instance = (CliprdrDataObject *)This;

	if (!pformatetc)
		return E_INVALIDARG;

	if (cliprdr_lookup_format(instance, pformatetc) == -1)
		return DV_E_FORMATETC;

	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_GetCanonicalFormatEtc(IDataObject *This,
																		 FORMATETC *pformatetcIn,
																		 FORMATETC *pformatetcOut)
{
	(void)This;
	(void)pformatetcIn;

	if (!pformatetcOut)
		return E_INVALIDARG;

	pformatetcOut->ptd = NULL;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_SetData(IDataObject *This, FORMATETC *pformatetc,
														   STGMEDIUM *pmedium, BOOL fRelease)
{
	(void)This;
	(void)pformatetc;
	(void)pmedium;
	(void)fRelease;
	return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_EnumFormatEtc(IDataObject *This,
																 DWORD dwDirection,
																 IEnumFORMATETC **ppenumFormatEtc)
{
	HRESULT result;
	CliprdrEnumFORMATETC *enumerator;
	CliprdrDataObject *instance = (CliprdrDataObject *)This;

	if (!instance || !ppenumFormatEtc)
		return E_INVALIDARG;

	if (dwDirection == DATADIR_GET)
	{
		result = CliprdrEnumFORMATETC_New(instance->m_nNumFormats,
											instance->m_pFormatEtc, &enumerator);
		*ppenumFormatEtc = (IEnumFORMATETC *)enumerator;
		return result;
	}
	else
	{
		return E_NOTIMPL;
	}
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_DAdvise(IDataObject *This, FORMATETC *pformatetc,
														   DWORD advf, IAdviseSink *pAdvSink,
														   DWORD *pdwConnection)
{
	(void)This;
	(void)pformatetc;
	(void)advf;
	(void)pAdvSink;
	(void)pdwConnection;
	return OLE_E_ADVISENOTSUPPORTED;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_DUnadvise(IDataObject *This, DWORD dwConnection)
{
	(void)This;
	(void)dwConnection;
	return OLE_E_ADVISENOTSUPPORTED;
}

static HRESULT STDMETHODCALLTYPE CliprdrDataObject_EnumDAdvise(IDataObject *This,
															   IEnumSTATDATA **ppenumAdvise)
{
	(void)This;
	(void)ppenumAdvise;
	return OLE_E_ADVISENOTSUPPORTED;
}

static CliprdrDataObject *CliprdrDataObject_New(UINT32 connID, FORMATETC *fmtetc, STGMEDIUM *stgmed, ULONG count,
												void *data)
{
	CliprdrDataObject *instance = NULL;
	IDataObject *iDataObject = NULL;
	instance = (CliprdrDataObject *)calloc(1, sizeof(CliprdrDataObject));

	if (!instance)
		goto error;

	instance->m_pFormatEtc = NULL;
	instance->m_pStgMedium = NULL;

	iDataObject = &instance->iDataObject;
	iDataObject->lpVtbl = NULL;
	iDataObject->lpVtbl = (IDataObjectVtbl *)calloc(1, sizeof(IDataObjectVtbl));

	if (!iDataObject->lpVtbl)
		goto error;

	iDataObject->lpVtbl->QueryInterface = CliprdrDataObject_QueryInterface;
	iDataObject->lpVtbl->AddRef = CliprdrDataObject_AddRef;
	iDataObject->lpVtbl->Release = CliprdrDataObject_Release;
	iDataObject->lpVtbl->GetData = CliprdrDataObject_GetData;
	iDataObject->lpVtbl->GetDataHere = CliprdrDataObject_GetDataHere;
	iDataObject->lpVtbl->QueryGetData = CliprdrDataObject_QueryGetData;
	iDataObject->lpVtbl->GetCanonicalFormatEtc = CliprdrDataObject_GetCanonicalFormatEtc;
	iDataObject->lpVtbl->SetData = CliprdrDataObject_SetData;
	iDataObject->lpVtbl->EnumFormatEtc = CliprdrDataObject_EnumFormatEtc;
	iDataObject->lpVtbl->DAdvise = CliprdrDataObject_DAdvise;
	iDataObject->lpVtbl->DUnadvise = CliprdrDataObject_DUnadvise;
	iDataObject->lpVtbl->EnumDAdvise = CliprdrDataObject_EnumDAdvise;
	instance->m_lRefCount = 1;
	instance->m_nNumFormats = count;
	instance->m_pData = data;
	instance->m_nStreams = 0;
	instance->m_pStream = NULL;
	instance->m_processID = GetCurrentProcessId();
	instance->m_connID = connID;

	if (count > 0)
	{
		ULONG i;
		instance->m_pFormatEtc = (FORMATETC *)calloc(count, sizeof(FORMATETC));

		if (!instance->m_pFormatEtc)
			goto error;

		instance->m_pStgMedium = (STGMEDIUM *)calloc(count, sizeof(STGMEDIUM));

		if (!instance->m_pStgMedium)
			goto error;

		for (i = 0; i < count; i++)
		{
			instance->m_pFormatEtc[i] = fmtetc[i];
			instance->m_pStgMedium[i] = stgmed[i];
		}
	}

	return instance;
error:
	CliprdrDataObject_Delete(instance);
	return NULL;
}

void CliprdrDataObject_Delete(CliprdrDataObject *instance)
{
	if (instance)
	{
		free(instance->iDataObject.lpVtbl);
		free(instance->m_pFormatEtc);
		free(instance->m_pStgMedium);

		if (instance->m_pStream)
		{
			ULONG i;

			for (i = 0; i < instance->m_nStreams; i++)
				CliprdrStream_Release(instance->m_pStream[i]);

			free(instance->m_pStream);
		}

		free(instance);
	}
}

static BOOL wf_create_file_obj(UINT32 *connID, wfClipboard *clipboard, IDataObject **ppDataObject)
{
	FORMATETC fmtetc[2];
	STGMEDIUM stgmeds[2];

	if (!ppDataObject)
		return FALSE;

	fmtetc[0].cfFormat = RegisterClipboardFormat(CFSTR_FILEDESCRIPTORW);
	fmtetc[0].dwAspect = DVASPECT_CONTENT;
	fmtetc[0].lindex = 0;
	fmtetc[0].ptd = NULL;
	fmtetc[0].tymed = TYMED_HGLOBAL;
	stgmeds[0].tymed = TYMED_HGLOBAL;
	stgmeds[0].hGlobal = NULL;
	stgmeds[0].pUnkForRelease = NULL;
	fmtetc[1].cfFormat = RegisterClipboardFormat(CFSTR_FILECONTENTS);
	fmtetc[1].dwAspect = DVASPECT_CONTENT;
	fmtetc[1].lindex = 0;
	fmtetc[1].ptd = NULL;
	fmtetc[1].tymed = TYMED_ISTREAM;
	stgmeds[1].tymed = TYMED_ISTREAM;
	stgmeds[1].pstm = NULL;
	stgmeds[1].pUnkForRelease = NULL;
	*ppDataObject = (IDataObject *)CliprdrDataObject_New(*connID, fmtetc, stgmeds, 2, clipboard);
	return (*ppDataObject) ? TRUE : FALSE;
}

static void wf_destroy_file_obj(IDataObject *instance)
{
	if (instance)
		IDataObject_Release(instance);
}

/**
 * IEnumFORMATETC
 */

static HRESULT cliprdr_format_deep_copy(FORMATETC *dest, const FORMATETC *source)
{
	SIZE_T target_device_size;

	if (!dest || !source)
		return E_INVALIDARG;

	*dest = *source;

	if (!source->ptd)
		return S_OK;

	dest->ptd = NULL;
	target_device_size = source->ptd->tdSize;
	if (target_device_size < offsetof(DVTARGETDEVICE, tdData))
		return DV_E_DVTARGETDEVICE;

	dest->ptd = (DVTARGETDEVICE *)CoTaskMemAlloc(target_device_size);
	if (!dest->ptd)
		return E_OUTOFMEMORY;

	CopyMemory(dest->ptd, source->ptd, target_device_size);
	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrEnumFORMATETC_QueryInterface(IEnumFORMATETC *This,
																	 REFIID riid, void **ppvObject)
{
	(void)This;
	if (!ppvObject)
		return E_INVALIDARG;

	if (IsEqualIID(riid, &IID_IEnumFORMATETC) || IsEqualIID(riid, &IID_IUnknown))
	{
		IEnumFORMATETC_AddRef(This);
		*ppvObject = This;
		return S_OK;
	}
	else
	{
		*ppvObject = 0;
		return E_NOINTERFACE;
	}
}

static ULONG STDMETHODCALLTYPE CliprdrEnumFORMATETC_AddRef(IEnumFORMATETC *This)
{
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance)
		return 0;

	return InterlockedIncrement(&instance->m_lRefCount);
}

static ULONG STDMETHODCALLTYPE CliprdrEnumFORMATETC_Release(IEnumFORMATETC *This)
{
	LONG count;
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance)
		return 0;

	count = InterlockedDecrement(&instance->m_lRefCount);

	if (count == 0)
	{
		CliprdrEnumFORMATETC_Delete(instance);
		return 0;
	}
	else
	{
		return count;
	}
}

static HRESULT STDMETHODCALLTYPE CliprdrEnumFORMATETC_Next(IEnumFORMATETC *This, ULONG celt,
														   FORMATETC *rgelt, ULONG *pceltFetched)
{
	HRESULT result = S_OK;
	ULONG copied = 0;
	LONG start_index;
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance || !celt || !rgelt)
		return E_INVALIDARG;

	start_index = instance->m_nIndex;
	while ((instance->m_nIndex < instance->m_nNumFormats) && (copied < celt))
	{
		result = cliprdr_format_deep_copy(&rgelt[copied],
										  &instance->m_pFormatEtc[instance->m_nIndex]);
		if (FAILED(result))
			break;
		copied++;
		instance->m_nIndex++;
	}

	if (FAILED(result))
	{
		while (copied > 0)
		{
			copied--;
			if (rgelt[copied].ptd)
			{
				CoTaskMemFree(rgelt[copied].ptd);
				rgelt[copied].ptd = NULL;
			}
		}
		instance->m_nIndex = start_index;
		if (pceltFetched != 0)
			*pceltFetched = 0;
		return result;
	}

	if (pceltFetched != 0)
		*pceltFetched = copied;

	return (copied == celt) ? S_OK : E_FAIL;
}

static HRESULT STDMETHODCALLTYPE CliprdrEnumFORMATETC_Skip(IEnumFORMATETC *This, ULONG celt)
{
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance)
		return E_INVALIDARG;

	if (instance->m_nIndex < 0 || instance->m_nIndex > instance->m_nNumFormats ||
		celt > (ULONG)(instance->m_nNumFormats - instance->m_nIndex))
		return E_FAIL;

	instance->m_nIndex += (LONG)celt;
	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrEnumFORMATETC_Reset(IEnumFORMATETC *This)
{
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance)
		return E_INVALIDARG;

	instance->m_nIndex = 0;
	return S_OK;
}

static HRESULT STDMETHODCALLTYPE CliprdrEnumFORMATETC_Clone(IEnumFORMATETC *This,
															IEnumFORMATETC **ppEnum)
{
	HRESULT result;
	CliprdrEnumFORMATETC *clone;
	CliprdrEnumFORMATETC *instance = (CliprdrEnumFORMATETC *)This;

	if (!instance || !ppEnum)
		return E_INVALIDARG;

	result = CliprdrEnumFORMATETC_New(instance->m_nNumFormats, instance->m_pFormatEtc,
										&clone);
	if (FAILED(result))
	{
		*ppEnum = NULL;
		return result;
	}

	clone->m_nIndex = instance->m_nIndex;
	*ppEnum = (IEnumFORMATETC *)clone;
	return S_OK;
}

static HRESULT CliprdrEnumFORMATETC_New(ULONG nFormats, FORMATETC *pFormatEtc,
									CliprdrEnumFORMATETC **ppInstance)
{
	ULONG i;
	HRESULT result = E_OUTOFMEMORY;
	CliprdrEnumFORMATETC *instance = NULL;
	IEnumFORMATETC *iEnumFORMATETC;

	if (!ppInstance)
		return E_INVALIDARG;

	*ppInstance = NULL;
	if ((nFormats != 0) && !pFormatEtc)
		return E_INVALIDARG;

	instance = (CliprdrEnumFORMATETC *)calloc(1, sizeof(CliprdrEnumFORMATETC));

	if (!instance)
		goto error;

	iEnumFORMATETC = &instance->iEnumFORMATETC;
	iEnumFORMATETC->lpVtbl = (IEnumFORMATETCVtbl *)calloc(1, sizeof(IEnumFORMATETCVtbl));

	if (!iEnumFORMATETC->lpVtbl)
		goto error;

	iEnumFORMATETC->lpVtbl->QueryInterface = CliprdrEnumFORMATETC_QueryInterface;
	iEnumFORMATETC->lpVtbl->AddRef = CliprdrEnumFORMATETC_AddRef;
	iEnumFORMATETC->lpVtbl->Release = CliprdrEnumFORMATETC_Release;
	iEnumFORMATETC->lpVtbl->Next = CliprdrEnumFORMATETC_Next;
	iEnumFORMATETC->lpVtbl->Skip = CliprdrEnumFORMATETC_Skip;
	iEnumFORMATETC->lpVtbl->Reset = CliprdrEnumFORMATETC_Reset;
	iEnumFORMATETC->lpVtbl->Clone = CliprdrEnumFORMATETC_Clone;
	instance->m_lRefCount = 1;
	instance->m_nIndex = 0;
	instance->m_nNumFormats = nFormats;

	if (nFormats > 0)
	{
		instance->m_pFormatEtc = (FORMATETC *)calloc(nFormats, sizeof(FORMATETC));

		if (!instance->m_pFormatEtc)
			goto error;

		for (i = 0; i < nFormats; i++)
		{
			result = cliprdr_format_deep_copy(&instance->m_pFormatEtc[i], &pFormatEtc[i]);
			if (FAILED(result))
				goto error;
		}
	}

	*ppInstance = instance;
	return S_OK;
error:
	CliprdrEnumFORMATETC_Delete(instance);
	return result;
}

void CliprdrEnumFORMATETC_Delete(CliprdrEnumFORMATETC *instance)
{
	LONG i;

	if (instance)
	{
		free(instance->iEnumFORMATETC.lpVtbl);

		if (instance->m_pFormatEtc)
		{
			for (i = 0; i < instance->m_nNumFormats; i++)
			{
				if (instance->m_pFormatEtc[i].ptd)
					CoTaskMemFree(instance->m_pFormatEtc[i].ptd);
			}

			free(instance->m_pFormatEtc);
		}

		free(instance);
	}
}

/***********************************************************************************/

static UINT32 get_local_format_id_by_name(wfClipboard *clipboard, const TCHAR *format_name)
{
	size_t i;
	formatMapping *map;
	WCHAR *unicode_name;
#if !defined(UNICODE)
	size_t size;
	int towchar_count;
#endif

	if (!clipboard || !format_name)
		return 0;

#if defined(UNICODE)
	unicode_name = _wcsdup(format_name);
	if (!unicode_name)
		return 0;
#else
	size = _tcslen(format_name);
	unicode_name = calloc(size + 1, sizeof(WCHAR));

	if (!unicode_name)
		return 0;

	towchar_count = MultiByteToWideChar(CP_OEMCP, 0, format_name, strlen(format_name), NULL, 0);
	if (towchar_count <= 0 || towchar_count > size)
		return 0;
	towchar_count = MultiByteToWideChar(CP_OEMCP, 0, format_name, strlen(format_name), unicode_name, size);
	if (towchar_count <= 0)
		return 0;
#endif

	for (i = 0; i < clipboard->map_size; i++)
	{
		map = &clipboard->format_mappings[i];

		if (map->name)
		{
			if (wcscmp(map->name, unicode_name) == 0)
			{
				free(unicode_name);
				return map->local_format_id;
			}
		}
	}

	free(unicode_name);
	return 0;
}

static BOOL file_transferring(wfClipboard *clipboard)
{
	return get_local_format_id_by_name(clipboard, CFSTR_FILEDESCRIPTORW) ? TRUE : FALSE;
}

static UINT32 get_remote_format_id(wfClipboard *clipboard, UINT32 local_format)
{
	UINT32 i;
	formatMapping *map;
	UINT32 result = local_format;

	if (!clipboard)
		return 0;

	AcquireSRWLockShared(&clipboard->format_map_lock);
	for (i = 0; i < clipboard->map_size; i++)
	{
		map = &clipboard->format_mappings[i];

		if (map->local_format_id == local_format)
		{
			result = map->remote_format_id;
			break;
		}
	}
	ReleaseSRWLockShared(&clipboard->format_map_lock);

	return result;
}

static BOOL map_ensure_capacity(wfClipboard *clipboard, size_t capacity)
{
	size_t old_size;
	formatMapping *new_map;

	if (!clipboard)
		return FALSE;

	if (!clipboard->format_mappings)
		return FALSE;

	if (capacity <= clipboard->map_capacity)
		return TRUE;

	if (capacity > WF_CLIPRDR_MAX_FORMATS ||
	    capacity > ((size_t)-1) / sizeof(formatMapping))
		return FALSE;

	old_size = clipboard->map_capacity;
	new_map =
		(formatMapping *)realloc(clipboard->format_mappings, sizeof(formatMapping) * capacity);

	if (!new_map)
		return FALSE;

	memset(new_map + old_size, 0, sizeof(formatMapping) * (capacity - old_size));
	clipboard->format_mappings = new_map;
	clipboard->map_capacity = capacity;
	return TRUE;
}

/* Requires format_map_lock until the clipboard STA thread has exited. */
static BOOL clear_format_map(wfClipboard *clipboard)
{
	size_t i;
	formatMapping *map;

	if (!clipboard)
		return FALSE;

	if (clipboard->format_mappings)
	{
		for (i = 0; i < clipboard->map_capacity; i++)
		{
			map = &clipboard->format_mappings[i];
			map->remote_format_id = 0;
			map->local_format_id = 0;
			free(map->name);
			map->name = NULL;
		}
	}

	clipboard->map_size = 0;
	return TRUE;
}

static UINT cliprdr_send_tempdir(wfClipboard *clipboard)
{
	CLIPRDR_TEMP_DIRECTORY tempDirectory;

	if (!clipboard)
		return -1;

	// to-do:
	// Directly use the environment variable `TEMP` is not safe.
	// But this function is not used for now.
	if (GetEnvironmentVariableA("TEMP", tempDirectory.szTempDir, sizeof(tempDirectory.szTempDir)) ==
		0)
		return -1;

	return clipboard->context->TempDirectory(clipboard->context, &tempDirectory);
}

static BOOL cliprdr_GetUpdatedClipboardFormats(wfClipboard *clipboard, PUINT lpuiFormats,
											   UINT cFormats, PUINT pcFormatsOut)
{
	UINT index = 0;
	UINT format = 0;
	BOOL clipboardOpen = FALSE;

	if (!clipboard->legacyApi)
		return clipboard->GetUpdatedClipboardFormats(lpuiFormats, cFormats, pcFormatsOut);

	clipboardOpen = try_open_clipboard(clipboard->hwnd);

	if (!clipboardOpen)
	{
		*pcFormatsOut = 0;
		return TRUE; /* Other app holding clipboard */
	}

	while (index < cFormats)
	{
		format = EnumClipboardFormats(format);

		if (!format)
			break;

		lpuiFormats[index] = format;
		index++;
	}

	*pcFormatsOut = index;
	CloseClipboard();
	return TRUE;
}

static UINT cliprdr_send_format_list(wfClipboard *clipboard, UINT32 connID)
{
	UINT rc;
	int count = 0;
	UINT32 index;
	UINT32 numFormats = 0;
	char formatName[1024];
	CLIPRDR_FORMAT *formats = NULL;
	CLIPRDR_FORMAT_LIST formatList = {0};

	if (!clipboard)
		return ERROR_INTERNAL_ERROR;

	if (!IsClipboardFormatAvailable(CF_HDROP))
	{
		return ERROR_SUCCESS;
	}

	ZeroMemory(&formatList, sizeof(CLIPRDR_FORMAT_LIST));

	/* Ignore if other app is holding clipboard */
	if (try_open_clipboard(clipboard->hwnd))
	{
		if (!IsClipboardFormatAvailable(CF_HDROP))
		{
			if (!CloseClipboard())
				return ERROR_INTERNAL_ERROR;
			return ERROR_SUCCESS;
		}

		// If current process is running as service with SYSTEM user.
		// Clipboard api works fine for text, but copying files works no good.
		// GetLastError() returns various error codes
		count = CountClipboardFormats();
		if (count == 0)
		{
			CloseClipboard();
			return CHANNEL_RC_NULL_DATA;
		}

		numFormats = (UINT32)count;
		if (numFormats < WF_CLIPRDR_FILE_FORMAT_COUNT + 1)
			numFormats = WF_CLIPRDR_FILE_FORMAT_COUNT + 1;
		formats = (CLIPRDR_FORMAT *)calloc(numFormats, sizeof(CLIPRDR_FORMAT));

		if (!formats)
		{
			CloseClipboard();
			return CHANNEL_RC_NO_MEMORY;
		}

		index = 0;
		// IsClipboardFormatAvailable(CF_HDROP) is checked above
		UINT fsid = RegisterClipboardFormat(CFSTR_FILEDESCRIPTORW);
		UINT fcid = RegisterClipboardFormat(CFSTR_FILECONTENTS);
		if (!fsid || !fcid)
		{
			CloseClipboard();
			free(formats);
			return ERROR_INTERNAL_ERROR;
		}
		formats[index++].formatId = fsid;
		formats[index++].formatId = fcid;
		numFormats = index;

		if (!CloseClipboard())
		{
			free(formats);
			return ERROR_INTERNAL_ERROR;
		}

		for (index = 0; index < numFormats; index++)
		{
			if (GetClipboardFormatNameA(formats[index].formatId, formatName, sizeof(formatName)))
			{
				formats[index].formatName = _strdup(formatName);
			}
			else
			{
				formats[index].formatName = NULL;
			}
		}
		if (clipboard->drag_out_marker)
		{
			/* Answering a drag-out request: tell the peer these files are dragged. */
			formats[numFormats].formatId = RUSTDESK_DRAG_OUT_FORMAT_ID;
			formats[numFormats].formatName = clipboard->drag_out_marker;
			clipboard->drag_out_marker = NULL;
			numFormats++;
		}
	}

	formatList.connID = connID;
	formatList.numFormats = numFormats;
	formatList.formats = formats;
	formatList.msgType = CB_FORMAT_LIST;

	// send
	rc = clipboard->context->ClientFormatList(clipboard->context, &formatList);
	// No need to check `rc`, `copied` is only used to indicate `Ctrl+C` is pressed.
	clipboard->copied = TRUE;

	for (index = 0; index < numFormats; index++)
	{
		if (formats[index].formatName != NULL)
		{
			free(formats[index].formatName);
			formats[index].formatName = NULL;
		}
	}
	free(formats);

	return rc;
}

// Ensure the event is not signaled, and reset it if it is.
UINT try_reset_event(HANDLE event)
{
	if (!event)
	{
		return ERROR_INTERNAL_ERROR;
	}

	DWORD result = WaitForSingleObject(event, 0);
	if (result == WAIT_OBJECT_0)
	{
		if (!ResetEvent(event))
		{
			return GetLastError();
		}
		else
		{
			return ERROR_SUCCESS;
		}
	}
	else if (result == WAIT_TIMEOUT)
	{
		return ERROR_SUCCESS;
	}
	else
	{
		return ERROR_INTERNAL_ERROR;
	}
}

UINT wait_response_event(UINT32 connID, wfClipboard *clipboard, HANDLE event, BOOL* recvedFlag, void **data)
{
	UINT rc = ERROR_SUCCESS;
	clipboard->context->IsStopped = FALSE;
	DWORD waitOnceTimeoutMillis = 50;
	int waitCount = 1000 * clipboard->context->ResponseWaitTimeoutSecs / waitOnceTimeoutMillis;
	int i = 0;
	for (; i < waitCount; i++)
	{
		DWORD waitRes = WaitForSingleObject(event, waitOnceTimeoutMillis);
		if (waitRes == WAIT_TIMEOUT && clipboard->context->IsStopped == FALSE)
		{
			if ((*recvedFlag) == TRUE) {
				// The data has been received, but the event is still not signaled.
				// We just skip the rest of the waiting and reset the flag.
				*recvedFlag = FALSE;
				// Explicitly set the waitRes to WAIT_OBJECT_0, because we have received the data.
				waitRes = WAIT_OBJECT_0;
			} else {
				// The data has not been received yet, we should continue to wait.
				continue;
			}
		}

		if (!ResetEvent(event))
		{
			// NOTE: critical error here, crash may be better
		}

		if (clipboard->context->IsStopped == TRUE)
		{
			wf_do_empty_cliprdr(clipboard, 0);
			rc = ERROR_INTERNAL_ERROR;
		}

		if (waitRes != WAIT_OBJECT_0)
		{
			return ERROR_INTERNAL_ERROR;
		}

		if ((*data) == NULL)
		{
			rc = ERROR_INTERNAL_ERROR;
		}

		return rc;
	}

	if (i == waitCount)
	{
		NOTIFICATION_MESSAGE msg;
		msg.type = 2;
		msg.msg = "clipboard_wait_response_timeout_tip";
		msg.details = NULL;
		clipboard->context->NotifyClipboardMsg(connID, &msg);
		rc = ERROR_INTERNAL_ERROR;

		if (!ResetEvent(event))
		{
			// NOTE: critical error here, crash may be better
		}
	}
	else if ((*data) != NULL)
	{
		if (!ResetEvent(event))
		{
			// NOTE: critical error here, crash may be better
		}
		return ERROR_SUCCESS;
	}

	return ERROR_INTERNAL_ERROR;
}

static UINT cliprdr_send_data_request(UINT32 connID, wfClipboard *clipboard, UINT32 formatId)
{
	UINT rc;
	UINT32 remoteFormatId;
	CLIPRDR_FORMAT_DATA_REQUEST formatDataRequest;

	if (!clipboard || !clipboard->context || !clipboard->context->ClientFormatDataRequest)
		return ERROR_INTERNAL_ERROR;

	AcquireSRWLockExclusive(&clipboard->format_data_lock);
	if (clipboard->format_data_pending || clipboard->hmem)
	{
		ReleaseSRWLockExclusive(&clipboard->format_data_lock);
		return ERROR_BUSY;
	}
	rc = try_reset_event(clipboard->formatDataRespEvent);
	if (rc != ERROR_SUCCESS)
	{
		ReleaseSRWLockExclusive(&clipboard->format_data_lock);
		return rc;
	}
	clipboard->formatDataRespReceived = FALSE;
	clipboard->format_data_conn_id = connID;
	clipboard->format_data_pending = TRUE;
	ReleaseSRWLockExclusive(&clipboard->format_data_lock);

	remoteFormatId = get_remote_format_id(clipboard, formatId);

	formatDataRequest.connID = connID;
	formatDataRequest.requestedFormatId = remoteFormatId;
	clipboard->requestedFormatId = formatId;
	rc = clipboard->context->ClientFormatDataRequest(clipboard->context, &formatDataRequest);
	if (rc == ERROR_SUCCESS)
	{
		rc = wait_response_event(connID, clipboard, clipboard->formatDataRespEvent,
			&clipboard->formatDataRespReceived, &clipboard->hmem);
	}

	AcquireSRWLockExclusive(&clipboard->format_data_lock);
	clipboard->format_data_pending = FALSE;
	if (rc != ERROR_SUCCESS)
	{
		if (clipboard->hmem && GlobalFree(clipboard->hmem))
			rc = ERROR_INTERNAL_ERROR;
		else
		{
			clipboard->hmem = NULL;
			clipboard->hmem_data_len = 0;
		}
	}
	ReleaseSRWLockExclusive(&clipboard->format_data_lock);
	return rc;
}

static UINT cliprdr_send_request_filecontents(wfClipboard *clipboard, UINT32 connID, UINT32 streamId,
									   UINT32 clipDataId, ULONG index, UINT32 flag,
									   DWORD positionhigh, DWORD positionlow, ULONG nreq)
{
	UINT rc;
	CLIPRDR_FILE_CONTENTS_REQUEST fileContentsRequest = { 0 };

	if (!clipboard || !clipboard->context || !clipboard->context->ClientFileContentsRequest)
		return ERROR_INTERNAL_ERROR;

	rc = try_reset_event(clipboard->req_fevent);
	if (rc != ERROR_SUCCESS)
	{
		return rc;
	}
	clipboard->req_f_received = FALSE;
	clipboard->req_f_conn_id_expected = connID;
	clipboard->req_f_stream_id_expected = streamId;
	clipboard->req_fsize_expected = nreq;

	fileContentsRequest.connID = connID;
	fileContentsRequest.streamId = streamId;
	fileContentsRequest.listIndex = index;
	fileContentsRequest.dwFlags = flag;
	fileContentsRequest.nPositionLow = positionlow;
	fileContentsRequest.nPositionHigh = positionhigh;
	fileContentsRequest.cbRequested = nreq;
	fileContentsRequest.haveClipDataId = TRUE;
	fileContentsRequest.clipDataId = clipDataId;
	fileContentsRequest.msgFlags = 0;
	rc = clipboard->context->ClientFileContentsRequest(clipboard->context, &fileContentsRequest);
	if (rc != ERROR_SUCCESS)
	{
		return rc;
	}

	return wait_response_event(connID, clipboard, clipboard->req_fevent, &clipboard->req_f_received, (void **)&clipboard->req_fdata);
}

static UINT cliprdr_send_response_filecontents(
	wfClipboard *clipboard,
	UINT32 connID,
	UINT16 msgFlags,
	UINT32 streamId,
	UINT32 size,
	BYTE *data)
{
	CLIPRDR_FILE_CONTENTS_RESPONSE fileContentsResponse;

	if (!clipboard || !clipboard->context || !clipboard->context->ClientFileContentsResponse)
		return ERROR_INTERNAL_ERROR;

	fileContentsResponse.connID = connID;
	fileContentsResponse.streamId = streamId;
	fileContentsResponse.cbRequested = size;
	fileContentsResponse.requestedData = data;
	fileContentsResponse.msgFlags = msgFlags;
	return clipboard->context->ClientFileContentsResponse(clipboard->context,
														  &fileContentsResponse);
}


/***********************************************************************************
 * Drag and drop of files dropped onto the remote view.
 *
 * The peer has already offered the files through the clipboard file channel, so
 * clipboard->data_obj serves FileGroupDescriptorW / FileContents. Hand that same
 * object to DoDragDrop at the cursor position (the peer moved the cursor to the
 * drop point). The drop source ends the drag by itself after a short moment, so
 * the target under the cursor (an Explorer folder, the desktop or any application
 * accepting virtual files) receives a normal drop and copies the files.
 **********************************************************************************/

/* Drag and drop diagnostics: %TEMP%\rustdesk-dragdrop.log */
static void wf_dd_log(const char *fmt, ...)
{
	char path[MAX_PATH];
	DWORD n = GetTempPathA(MAX_PATH, path);
	FILE *f = NULL;
	SYSTEMTIME st;
	va_list args;
	if (n == 0 || n > MAX_PATH - 32)
		return;
	if (FAILED(StringCchCatA(path, MAX_PATH, "rustdesk-dragdrop.log")))
		return;
	if (fopen_s(&f, path, "a") != 0 || !f)
		return;
	GetLocalTime(&st);
	fprintf(f, "%02u:%02u:%02u.%03u [pid %lu] ", st.wHour, st.wMinute, st.wSecond,
	        st.wMilliseconds, GetCurrentProcessId());
	va_start(args, fmt);
	vfprintf(f, fmt, args);
	va_end(args);
	fputc('\n', f);
	fclose(f);
}

typedef struct
{
	IDropSource iDropSource;
	LONG refs;
	DWORD start_tick;
	UINT calls;
} CliprdrDropSource;

/* Let the target see DragEnter/DragOver before the drop. */
#define WF_DRAG_DROP_MIN_MS 250
#define WF_DRAG_DROP_MIN_CALLS 3
/* Never keep the drag loop alive for long if something goes wrong. */
#define WF_DRAG_DROP_TIMEOUT_MS 5000

static HRESULT STDMETHODCALLTYPE CliprdrDropSource_QueryInterface(IDropSource *This, REFIID riid,
																   void **ppvObject)
{
	if (!ppvObject)
		return E_INVALIDARG;
	if (IsEqualIID(riid, &IID_IDropSource) || IsEqualIID(riid, &IID_IUnknown))
	{
		IDropSource_AddRef(This);
		*ppvObject = This;
		return S_OK;
	}
	*ppvObject = NULL;
	return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE CliprdrDropSource_AddRef(IDropSource *This)
{
	CliprdrDropSource *instance = (CliprdrDropSource *)This;
	return (ULONG)InterlockedIncrement(&instance->refs);
}

static ULONG STDMETHODCALLTYPE CliprdrDropSource_Release(IDropSource *This)
{
	CliprdrDropSource *instance = (CliprdrDropSource *)This;
	LONG count = InterlockedDecrement(&instance->refs);
	if (count == 0)
	{
		free(instance->iDropSource.lpVtbl);
		free(instance);
	}
	return (ULONG)count;
}

/* DoDragDrop's modal loop only advances (and only calls QueryContinueDrag) when
 * mouse or keyboard input arrives. Nobody touches the mouse on this side, so a
 * helper thread keeps feeding it tiny back-and-forth moves until the drag ends.
 * Without this the loop waits forever and blocks this clipboard thread. */
typedef struct
{
	DWORD sta_thread_id;
	volatile LONG done;
} WfDragPump;

#define WF_DRAG_PUMP_INTERVAL_MS 30
#define WF_DRAG_PUMP_MAX_TICKS ((WF_DRAG_DROP_TIMEOUT_MS + 2000) / WF_DRAG_PUMP_INTERVAL_MS)

static DWORD WINAPI wf_drag_pump_proc(LPVOID param)
{
	WfDragPump *pump = (WfDragPump *)param;
	UINT i;
	UINT sent_ok = 0;
	for (i = 0; i < WF_DRAG_PUMP_MAX_TICKS && !pump->done; i++)
	{
		INPUT input;
		POINT pt = {0, 0};
		ZeroMemory(&input, sizeof(input));
		input.type = INPUT_MOUSE;
		input.mi.dx = (i % 2) ? 1 : -1;
		input.mi.dy = 0;
		input.mi.dwFlags = MOUSEEVENTF_MOVE;
		if (SendInput(1, &input, sizeof(INPUT)) == 1)
			sent_ok++;
		/* Also wake the loop directly, in case injected input is not delivered. */
		GetCursorPos(&pt);
		PostThreadMessage(pump->sta_thread_id, WM_MOUSEMOVE, 0, MAKELPARAM(pt.x, pt.y));
		Sleep(WF_DRAG_PUMP_INTERVAL_MS);
	}
	wf_dd_log("drag pump stopped after %u ticks, SendInput ok %u", i, sent_ok);
	return 0;
}

static HRESULT STDMETHODCALLTYPE CliprdrDropSource_QueryContinueDrag(IDropSource *This,
																	  BOOL fEscapePressed,
																	  DWORD grfKeyState)
{
	CliprdrDropSource *instance = (CliprdrDropSource *)This;
	DWORD elapsed;
	(void)grfKeyState;

	if (fEscapePressed)
		return DRAGDROP_S_CANCEL;

	instance->calls++;
	elapsed = GetTickCount() - instance->start_tick;
	if (elapsed > WF_DRAG_DROP_TIMEOUT_MS)
		return DRAGDROP_S_CANCEL;

	if (instance->calls == 1)
		wf_dd_log("QueryContinueDrag first call after %lu ms", elapsed);
	if (instance->calls < WF_DRAG_DROP_MIN_CALLS || elapsed < WF_DRAG_DROP_MIN_MS)
		return S_OK;
	return DRAGDROP_S_DROP;
}

static HRESULT STDMETHODCALLTYPE CliprdrDropSource_GiveFeedback(IDropSource *This, DWORD dwEffect)
{
	(void)This;
	(void)dwEffect;
	return DRAGDROP_S_USEDEFAULTCURSORS;
}

static IDropSource *CliprdrDropSource_New(void)
{
	CliprdrDropSource *instance = (CliprdrDropSource *)calloc(1, sizeof(CliprdrDropSource));
	IDropSourceVtbl *vtbl;
	if (!instance)
		return NULL;
	vtbl = (IDropSourceVtbl *)calloc(1, sizeof(IDropSourceVtbl));
	if (!vtbl)
	{
		free(instance);
		return NULL;
	}
	vtbl->QueryInterface = CliprdrDropSource_QueryInterface;
	vtbl->AddRef = CliprdrDropSource_AddRef;
	vtbl->Release = CliprdrDropSource_Release;
	vtbl->QueryContinueDrag = CliprdrDropSource_QueryContinueDrag;
	vtbl->GiveFeedback = CliprdrDropSource_GiveFeedback;
	instance->iDropSource.lpVtbl = vtbl;
	instance->refs = 1;
	instance->start_tick = GetTickCount();
	instance->calls = 0;
	return &instance->iDropSource;
}

static void wf_do_ole_drag_drop(wfClipboard *clipboard)
{
	IDataObject *data_obj = NULL;
	IDropSource *drop_source = NULL;
	DWORD effect = DROPEFFECT_NONE;
	HRESULT hr;

	if (!clipboard)
		return;

	if (WaitForSingleObject(clipboard->data_obj_mutex, INFINITE) != WAIT_OBJECT_0)
		return;
	data_obj = clipboard->data_obj;
	if (data_obj)
		IDataObject_AddRef(data_obj);
	ReleaseMutex(clipboard->data_obj_mutex);

	if (!data_obj)
	{
		wf_dd_log("drag and drop: no file data object");
		return;
	}

	drop_source = CliprdrDropSource_New();
	if (!drop_source)
	{
		IDataObject_Release(data_obj);
		return;
	}

	{
		POINT pt = {0, 0};
		HWND under = NULL;
		GetCursorPos(&pt);
		under = WindowFromPoint(pt);
		wf_dd_log("DoDragDrop start at (%ld, %ld), window under cursor %p", pt.x, pt.y, under);
	}
	{
		WfDragPump *pump = (WfDragPump *)calloc(1, sizeof(WfDragPump));
		HANDLE pump_thread = NULL;
		if (pump)
		{
			pump->sta_thread_id = GetCurrentThreadId();
			pump_thread = CreateThread(NULL, 0, wf_drag_pump_proc, pump, 0, NULL);
			if (!pump_thread)
				wf_dd_log("failed to start the drag pump thread: %lu", GetLastError());
		}
		hr = DoDragDrop(data_obj, drop_source, DROPEFFECT_COPY, &effect);
		if (pump)
		{
			InterlockedExchange(&pump->done, 1);
			if (pump_thread)
			{
				WaitForSingleObject(pump_thread, 2000);
				CloseHandle(pump_thread);
			}
			free(pump);
		}
	}
	wf_dd_log("DoDragDrop returned 0x%08lx, effect %lu, QueryContinueDrag calls %u", hr, effect,
	          ((CliprdrDropSource *)drop_source)->calls);

	IDropSource_Release(drop_source);
	IDataObject_Release(data_obj);
}


/***********************************************************************************
 * Dropping into an Explorer folder or onto the desktop.
 *
 * Explorer does not accept these virtual files through DoDragDrop, so when the
 * cursor is over an Explorer window or the desktop, find the folder shown there
 * and run Explorer's own "Paste" on it. The clipboard already holds the files
 * (exactly like after Ctrl+C on the peer), so this is a normal paste into the
 * folder under the cursor, with Explorer's progress and conflict dialogs.
 **********************************************************************************/

static const GUID WF_SID_STopLevelBrowser = {
	0x4C96BE40, 0x915C, 0x11CF, {0x99, 0xD3, 0x00, 0xAA, 0x00, 0x4A, 0xE8, 0x37}};
static const GUID WF_BHID_SFUIObject = {
	0x3981E225, 0xF559, 0x11D3, {0x8E, 0x3A, 0x00, 0xC0, 0x4F, 0x68, 0x37, 0xD5}};

static void wf_dd_log_integrity(void)
{
	HANDLE token = NULL;
	BYTE buf[64];
	DWORD len = 0;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token))
		return;
	if (GetTokenInformation(token, TokenIntegrityLevel, buf, sizeof(buf), &len))
	{
		TOKEN_MANDATORY_LABEL *label = (TOKEN_MANDATORY_LABEL *)buf;
		DWORD level = *GetSidSubAuthority(label->Label.Sid,
		                                  (DWORD)(UCHAR)(*GetSidSubAuthorityCount(label->Label.Sid) - 1));
		wf_dd_log("process integrity level 0x%lx", level);
	}
	CloseHandle(token);
}

/* The folder shown in the Explorer window `root`, or NULL. */
static IShellItem *wf_explorer_window_folder(HWND root)
{
	IShellWindows *windows = NULL;
	long count = 0;
	long i;
	IShellItem *result = NULL;
	HRESULT hr = CoCreateInstance(&CLSID_ShellWindows, NULL, CLSCTX_ALL, &IID_IShellWindows,
	                              (void **)&windows);
	if (FAILED(hr) || !windows)
	{
		wf_dd_log("ShellWindows unavailable: 0x%08lx", hr);
		return NULL;
	}
	IShellWindows_get_Count(windows, &count);
	for (i = 0; i < count && !result; i++)
	{
		VARIANT index;
		IDispatch *disp = NULL;
		IWebBrowserApp *app = NULL;
		SHANDLE_PTR handle = 0;
		VariantInit(&index);
		index.vt = VT_I4;
		index.lVal = i;
		if (FAILED(IShellWindows_Item(windows, index, &disp)) || !disp)
			continue;
		if (SUCCEEDED(IDispatch_QueryInterface(disp, &IID_IWebBrowserApp, (void **)&app)) && app)
		{
			if (SUCCEEDED(IWebBrowserApp_get_HWND(app, &handle)) && (HWND)handle == root)
			{
				IServiceProvider *sp = NULL;
				IShellBrowser *browser = NULL;
				IShellView *view = NULL;
				IFolderView *folder_view = NULL;
				IPersistFolder2 *persist = NULL;
				PIDLIST_ABSOLUTE pidl = NULL;
				if (SUCCEEDED(IWebBrowserApp_QueryInterface(app, &IID_IServiceProvider, (void **)&sp)) &&
				    SUCCEEDED(IServiceProvider_QueryService(sp, &WF_SID_STopLevelBrowser, &IID_IShellBrowser,
				                                            (void **)&browser)) &&
				    SUCCEEDED(IShellBrowser_QueryActiveShellView(browser, &view)) &&
				    SUCCEEDED(IShellView_QueryInterface(view, &IID_IFolderView, (void **)&folder_view)) &&
				    SUCCEEDED(IFolderView_GetFolder(folder_view, &IID_IPersistFolder2, (void **)&persist)) &&
				    SUCCEEDED(IPersistFolder2_GetCurFolder(persist, &pidl)) && pidl)
				{
					WCHAR path[MAX_PATH] = L"";
					SHGetPathFromIDListW(pidl, path);
					wf_dd_log("explorer window folder: %ls", path);
					SHCreateItemFromIDList(pidl, &IID_IShellItem, (void **)&result);
					CoTaskMemFree(pidl);
				}
				if (persist)
					IPersistFolder2_Release(persist);
				if (folder_view)
					IFolderView_Release(folder_view);
				if (view)
					IShellView_Release(view);
				if (browser)
					IShellBrowser_Release(browser);
				if (sp)
					IServiceProvider_Release(sp);
			}
			IWebBrowserApp_Release(app);
		}
		IDispatch_Release(disp);
	}
	if (!result)
		wf_dd_log("explorer window not found among %ld shell windows", count);
	IShellWindows_Release(windows);
	return result;
}

/* The folder under the screen point, if it is an Explorer window or the desktop. */
static IShellItem *wf_folder_under_point(POINT pt)
{
	HWND hwnd = WindowFromPoint(pt);
	HWND root = hwnd ? GetAncestor(hwnd, GA_ROOT) : NULL;
	WCHAR cls[64] = L"";
	IShellItem *item = NULL;
	if (root)
		GetClassNameW(root, cls, 64);
	wf_dd_log("window under cursor %p, top level %p class %ls", hwnd, root, cls);
	if (wcscmp(cls, L"CabinetWClass") == 0 || wcscmp(cls, L"ExploreWClass") == 0)
	{
		item = wf_explorer_window_folder(root);
	}
	else if (wcscmp(cls, L"Progman") == 0 || wcscmp(cls, L"WorkerW") == 0)
	{
		WCHAR path[MAX_PATH] = L"";
		if (SUCCEEDED(SHGetFolderPathW(NULL, CSIDL_DESKTOPDIRECTORY, NULL, SHGFP_TYPE_CURRENT, path)))
		{
			wf_dd_log("desktop folder: %ls", path);
			SHCreateItemFromParsingName(path, NULL, &IID_IShellItem, (void **)&item);
		}
	}
	return item;
}

/* Run Explorer's "Paste" on `folder`, which pastes the clipboard files into it. */
static BOOL wf_paste_into_folder(wfClipboard *clipboard, IShellItem *folder)
{
	IContextMenu *menu = NULL;
	HMENU hmenu = NULL;
	CMINVOKECOMMANDINFOEX info;
	HRESULT hr = IShellItem_BindToHandler(folder, NULL, &WF_BHID_SFUIObject, &IID_IContextMenu,
	                                      (void **)&menu);
	if (FAILED(hr) || !menu)
	{
		wf_dd_log("folder context menu unavailable: 0x%08lx", hr);
		return FALSE;
	}
	hmenu = CreatePopupMenu();
	if (hmenu)
		IContextMenu_QueryContextMenu(menu, hmenu, 0, 1, 0x7FFF, CMF_NORMAL);
	ZeroMemory(&info, sizeof(info));
	info.cbSize = sizeof(info);
	info.fMask = CMIC_MASK_UNICODE;
	info.hwnd = clipboard->hwnd;
	info.lpVerb = "paste";
	info.lpVerbW = L"paste";
	info.nShow = SW_SHOWNORMAL;
	hr = IContextMenu_InvokeCommand(menu, (LPCMINVOKECOMMANDINFO)&info);
	wf_dd_log("paste into folder returned 0x%08lx", hr);
	if (hmenu)
		DestroyMenu(hmenu);
	IContextMenu_Release(menu);
	return SUCCEEDED(hr);
}

static void wf_do_drag_drop(wfClipboard *clipboard)
{
	POINT pt = {0, 0};
	IShellItem *folder = NULL;
	static BOOL integrity_logged = FALSE;
	if (!integrity_logged)
	{
		integrity_logged = TRUE;
		wf_dd_log_integrity();
	}
	GetCursorPos(&pt);
	folder = wf_folder_under_point(pt);
	if (folder)
	{
		BOOL ok = wf_paste_into_folder(clipboard, folder);
		IShellItem_Release(folder);
		if (ok)
			return;
	}
	/* Not over Explorer (or the paste failed): offer the files to whatever
	 * application is under the cursor through a regular drag and drop. */
	wf_do_ole_drag_drop(clipboard);
}


/***********************************************************************************
 * Drag out: a drag started in Explorer here leaves the peer's remote view.
 *
 * Find the files selected in the Explorer window (or on the desktop) the drag
 * comes from, cancel the drag here so nothing is dropped on this side, then put
 * the files on the clipboard (like Ctrl+C) and send the file format list with a
 * marker naming them. The peer continues the drag natively and fetches the files
 * through the normal clipboard file channel when they are dropped.
 **********************************************************************************/

static IFolderView *wf_folder_view_from_dispatch(IDispatch *disp)
{
	IServiceProvider *sp = NULL;
	IShellBrowser *browser = NULL;
	IShellView *view = NULL;
	IFolderView *folder_view = NULL;
	if (SUCCEEDED(IDispatch_QueryInterface(disp, &IID_IServiceProvider, (void **)&sp)) &&
	    SUCCEEDED(IServiceProvider_QueryService(sp, &WF_SID_STopLevelBrowser, &IID_IShellBrowser,
	                                            (void **)&browser)) &&
	    SUCCEEDED(IShellBrowser_QueryActiveShellView(browser, &view)))
	{
		IShellView_QueryInterface(view, &IID_IFolderView, (void **)&folder_view);
	}
	if (view)
		IShellView_Release(view);
	if (browser)
		IShellBrowser_Release(browser);
	if (sp)
		IServiceProvider_Release(sp);
	return folder_view;
}

/* The folder view of the Explorer window `root`, or of the desktop. */
static IFolderView *wf_folder_view_for_window(HWND root, BOOL desktop)
{
	IShellWindows *windows = NULL;
	IFolderView *result = NULL;
	if (FAILED(CoCreateInstance(&CLSID_ShellWindows, NULL, CLSCTX_ALL, &IID_IShellWindows,
	                            (void **)&windows)) ||
	    !windows)
		return NULL;
	if (desktop)
	{
		VARIANT loc, empty;
		long hwnd = 0;
		IDispatch *disp = NULL;
		VariantInit(&loc);
		VariantInit(&empty);
		loc.vt = VT_I4;
		loc.lVal = CSIDL_DESKTOP;
		if (SUCCEEDED(IShellWindows_FindWindowSW(windows, &loc, &empty, SWC_DESKTOP, &hwnd,
		                                         SWFO_NEEDDISPATCH, &disp)) &&
		    disp)
		{
			result = wf_folder_view_from_dispatch(disp);
			IDispatch_Release(disp);
		}
	}
	else
	{
		long count = 0;
		long i;
		IShellWindows_get_Count(windows, &count);
		for (i = 0; i < count && !result; i++)
		{
			VARIANT index;
			IDispatch *disp = NULL;
			IWebBrowserApp *app = NULL;
			SHANDLE_PTR handle = 0;
			VariantInit(&index);
			index.vt = VT_I4;
			index.lVal = i;
			if (FAILED(IShellWindows_Item(windows, index, &disp)) || !disp)
				continue;
			if (SUCCEEDED(IDispatch_QueryInterface(disp, &IID_IWebBrowserApp, (void **)&app)) && app)
			{
				if (SUCCEEDED(IWebBrowserApp_get_HWND(app, &handle)) && (HWND)handle == root)
					result = wf_folder_view_from_dispatch(disp);
				IWebBrowserApp_Release(app);
			}
			IDispatch_Release(disp);
		}
	}
	IShellWindows_Release(windows);
	return result;
}

/* Is a shell drag in progress? Explorer shows its drag image in a SysDragImage window. */
static BOOL wf_shell_drag_in_progress(void)
{
	HWND image = FindWindowW(L"SysDragImage", NULL);
	GUITHREADINFO gti;
	WCHAR cls[64] = L"";
	HWND fg = GetForegroundWindow();
	ZeroMemory(&gti, sizeof(gti));
	gti.cbSize = sizeof(gti);
	if (fg && GetGUIThreadInfo(GetWindowThreadProcessId(fg, NULL), &gti) && gti.hwndCapture)
		GetClassNameW(gti.hwndCapture, cls, 64);
	wf_dd_log("drag out: drag image window %p visible %d, capture %p class %ls", image,
	          image ? IsWindowVisible(image) : 0, gti.hwndCapture, cls);
	if (image && IsWindowVisible(image))
		return TRUE;
	return gti.hwndCapture && (wcsstr(cls, L"Drag") || wcscmp(cls, L"CLIPBRDWNDCLASS") == 0);
}

static void wf_send_key(WORD vk, BOOL up)
{
	INPUT input;
	ZeroMemory(&input, sizeof(input));
	input.type = INPUT_KEYBOARD;
	input.ki.wVk = vk;
	input.ki.dwFlags = up ? KEYEVENTF_KEYUP : 0;
	SendInput(1, &input, sizeof(INPUT));
}

static void wf_send_left_up(void)
{
	INPUT input;
	ZeroMemory(&input, sizeof(input));
	input.type = INPUT_MOUSE;
	input.mi.dwFlags = MOUSEEVENTF_LEFTUP;
	SendInput(1, &input, sizeof(INPUT));
}

static void wf_do_drag_out(wfClipboard *clipboard)
{
	HWND fg = GetForegroundWindow();
	HWND root = fg ? GetAncestor(fg, GA_ROOT) : NULL;
	WCHAR cls[64] = L"";
	IFolderView *folder_view = NULL;
	IShellItemArray *selection = NULL;
	DWORD count = 0;
	DWORD i;
	size_t drop_chars = 1; /* final terminator */
	WCHAR **paths = NULL;
	BOOL *dirs = NULL;
	char *marker = NULL;
	size_t marker_len = 0;
	HGLOBAL hdrop = NULL;
	BOOL ok = FALSE;

	if (!wf_shell_drag_in_progress())
	{
		wf_dd_log("drag out: no shell drag in progress, ignoring");
		return;
	}
	if (root)
		GetClassNameW(root, cls, 64);
	wf_dd_log("drag out: foreground %p class %ls", root, cls);
	if (wcscmp(cls, L"CabinetWClass") == 0 || wcscmp(cls, L"ExploreWClass") == 0)
		folder_view = wf_folder_view_for_window(root, FALSE);
	else if (wcscmp(cls, L"Progman") == 0 || wcscmp(cls, L"WorkerW") == 0)
		folder_view = wf_folder_view_for_window(root, TRUE);
	if (!folder_view)
	{
		wf_dd_log("drag out: no Explorer folder view for the drag source");
		return;
	}
	if (FAILED(IFolderView_Items(folder_view, SVGIO_SELECTION, &IID_IShellItemArray, (void **)&selection)) ||
	    !selection || FAILED(IShellItemArray_GetCount(selection, &count)) || count == 0)
	{
		wf_dd_log("drag out: nothing selected");
		goto done;
	}

	paths = (WCHAR **)calloc(count, sizeof(WCHAR *));
	dirs = (BOOL *)calloc(count, sizeof(BOOL));
	marker = (char *)calloc(RUSTDESK_DRAG_OUT_MAX_NAME + 1, 1);
	if (!paths || !dirs || !marker)
		goto done;
	StringCchCopyA(marker, RUSTDESK_DRAG_OUT_MAX_NAME, RUSTDESK_DRAG_OUT_PREFIX);
	marker_len = strlen(marker);

	for (i = 0; i < count; i++)
	{
		IShellItem *item = NULL;
		LPWSTR path = NULL;
		if (FAILED(IShellItemArray_GetItemAt(selection, i, &item)) || !item)
			continue;
		if (SUCCEEDED(IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path)) && path)
		{
			DWORD attrs = GetFileAttributesW(path);
			LPCWSTR name = wcsrchr(path, L'\\');
			char name_utf8[MAX_PATH * 4];
			int n;
			name = name ? name + 1 : path;
			n = WideCharToMultiByte(CP_UTF8, 0, name, -1, name_utf8, sizeof(name_utf8), NULL, NULL);
			if (n > 0 && marker_len + 3 + (size_t)n < RUSTDESK_DRAG_OUT_MAX_NAME)
			{
				BOOL is_dir = attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY);
				paths[i] = _wcsdup(path);
				dirs[i] = is_dir;
				drop_chars += wcslen(path) + 1;
				StringCchCatA(marker, RUSTDESK_DRAG_OUT_MAX_NAME, is_dir ? "d:" : "f:");
				StringCchCatA(marker, RUSTDESK_DRAG_OUT_MAX_NAME, name_utf8);
				StringCchCatA(marker, RUSTDESK_DRAG_OUT_MAX_NAME, "\n");
				marker_len = strlen(marker);
				wf_dd_log("drag out: %ls%s", path, is_dir ? " (folder)" : "");
			}
			CoTaskMemFree(path);
		}
		IShellItem_Release(item);
	}
	if (drop_chars <= 1)
	{
		wf_dd_log("drag out: no file system items selected");
		goto done;
	}

	/* Cancel Explorer's drag here first, so releasing the button drops nothing. */
	wf_send_key(VK_ESCAPE, FALSE);
	wf_send_key(VK_ESCAPE, TRUE);
	Sleep(60);
	wf_send_left_up();

	hdrop = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(DROPFILES) + drop_chars * sizeof(WCHAR));
	if (hdrop)
	{
		DROPFILES *df = (DROPFILES *)GlobalLock(hdrop);
		if (df)
		{
			WCHAR *p = (WCHAR *)((BYTE *)df + sizeof(DROPFILES));
			df->pFiles = sizeof(DROPFILES);
			df->fWide = TRUE;
			for (i = 0; i < count; i++)
			{
				if (!paths[i])
					continue;
				wcscpy_s(p, drop_chars - (p - (WCHAR *)((BYTE *)df + sizeof(DROPFILES))), paths[i]);
				p += wcslen(paths[i]) + 1;
			}
			*p = L'\0';
			GlobalUnlock(hdrop);
			if (try_open_clipboard(clipboard->hwnd))
			{
				EmptyClipboard();
				if (SetClipboardData(CF_HDROP, hdrop))
				{
					hdrop = NULL; /* owned by the clipboard now */
					ok = TRUE;
				}
				CloseClipboard();
			}
		}
	}
	if (!ok)
	{
		wf_dd_log("drag out: failed to put the files on the clipboard");
		goto done;
	}

	clipboard->drag_out_marker = marker;
	marker = NULL;
	wf_dd_log("drag out: sending the file list, rc %u", cliprdr_send_format_list(clipboard, 0));
	if (clipboard->drag_out_marker)
	{
		/* Not consumed (send failed early). */
		free(clipboard->drag_out_marker);
		clipboard->drag_out_marker = NULL;
	}

done:
	if (hdrop)
		GlobalFree(hdrop);
	if (paths)
	{
		for (i = 0; i < count; i++)
			free(paths[i]);
		free(paths);
	}
	free(dirs);
	free(marker);
	if (selection)
		IShellItemArray_Release(selection);
	IFolderView_Release(folder_view);
}

static LRESULT CALLBACK cliprdr_proc(HWND hWnd, UINT Msg, WPARAM wParam, LPARAM lParam)
{
	static wfClipboard *clipboard = NULL;

	switch (Msg)
	{
	case WM_CREATE:
		DEBUG_CLIPRDR("info: WM_CREATE");
		clipboard = (wfClipboard *)((CREATESTRUCT *)lParam)->lpCreateParams;
		clipboard->hwnd = hWnd;

		if (!clipboard->legacyApi)
			clipboard->AddClipboardFormatListener(hWnd);
		else
			clipboard->hWndNextViewer = SetClipboardViewer(hWnd);

		break;

	case WM_CLOSE:
		DEBUG_CLIPRDR("info: WM_CLOSE");

		if (!clipboard->legacyApi)
			clipboard->RemoveClipboardFormatListener(hWnd);

		break;

	case WM_DESTROY:
		if (clipboard->legacyApi)
			ChangeClipboardChain(hWnd, clipboard->hWndNextViewer);

		break;

	case WM_CLIPBOARDUPDATE:
		DEBUG_CLIPRDR("info: WM_CLIPBOARDUPDATE");
		// if (clipboard->sync)
		{
			if (!is_set_by_instance(clipboard))
			{
				if (clipboard->hmem)
				{
					GlobalFree(clipboard->hmem);
					clipboard->hmem = NULL;
				}

				cliprdr_send_format_list(clipboard, 0);
			}
		}

		break;

	case WM_RENDERALLFORMATS:
		DEBUG_CLIPRDR("info: WM_RENDERALLFORMATS");

		/* discard all contexts in clipboard */
		if (!try_open_clipboard(clipboard->hwnd))
		{
			DEBUG_CLIPRDR("OpenClipboard failed with 0x%x", GetLastError());
			break;
		}

		EmptyClipboard();
		CloseClipboard();
		break;

	case WM_RENDERFORMAT:
		DEBUG_CLIPRDR("info: WM_RENDERFORMAT");

		// https://docs.microsoft.com/en-us/windows/win32/dataxchg/wm-renderformat?redirectedfrom=MSDN
		// to-do: ensure usage of 0
		if (cliprdr_send_data_request(0, clipboard, (UINT32)wParam) != 0)
		{
			DEBUG_CLIPRDR("error: cliprdr_send_data_request failed.");
			break;
		}

		if (!SetClipboardData((UINT)wParam, clipboard->hmem))
		{
			DEBUG_CLIPRDR("SetClipboardData failed with 0x%x", GetLastError());

			if (clipboard->hmem)
			{
				GlobalFree(clipboard->hmem);
			}
		}

		/* SetClipboardData owns hmem on success; the failure path frees it above. */
		clipboard->hmem = NULL;
		clipboard->hmem_data_len = 0;
		break;

	case WM_DRAWCLIPBOARD:
		if (clipboard->legacyApi)
		{
			if ((GetClipboardOwner() != clipboard->hwnd) &&
				(S_FALSE == OleIsCurrentClipboard(clipboard->data_obj)))
			{
				cliprdr_send_format_list(clipboard, 0);
			}

			SendMessage(clipboard->hWndNextViewer, Msg, wParam, lParam);
		}

		break;

	case WM_CHANGECBCHAIN:
		if (clipboard->legacyApi)
		{
			HWND hWndCurrViewer = (HWND)wParam;
			HWND hWndNextViewer = (HWND)lParam;

			if (hWndCurrViewer == clipboard->hWndNextViewer)
				clipboard->hWndNextViewer = hWndNextViewer;
			else if (clipboard->hWndNextViewer)
				SendMessage(clipboard->hWndNextViewer, Msg, wParam, lParam);
		}

		break;

	case WM_CLIPRDR_MESSAGE:
		DEBUG_CLIPRDR("info: WM_CLIPRDR_MESSAGE");

		switch (wParam)
		{
		case OLE_SETCLIPBOARD:
			DEBUG_CLIPRDR("info: OLE_SETCLIPBOARD");

			if (WaitForSingleObject(clipboard->data_obj_mutex, INFINITE) != WAIT_OBJECT_0)
			{
				break;
			}

			if (clipboard->data_obj != NULL)
			{
				wf_destroy_file_obj(clipboard->data_obj);
				clipboard->data_obj = NULL;
			}
			if (wf_create_file_obj((UINT32 *)lParam, clipboard, &clipboard->data_obj))
			{
				HRESULT res = OleSetClipboard(clipboard->data_obj);
				if (res != S_OK)
				{
					if (clipboard->drag_drop_pending)
						wf_dd_log("OleSetClipboard failed 0x%08lx", res);
					wf_destroy_file_obj(clipboard->data_obj);
					clipboard->data_obj = NULL;
				}
				else if (InterlockedExchange(&clipboard->drag_drop_pending, 0))
				{
					wf_dd_log("clipboard file object set, starting drag and drop");
					/* Run the drag after the mutex is released, from a fresh message. */
					PostMessage(clipboard->hwnd, WM_CLIPRDR_MESSAGE, OLE_DODRAGDROP, 0);
				}
			}
			free((void *)lParam);

			if (!ReleaseMutex(clipboard->data_obj_mutex))
			{
				// critical error!!!
			}

			break;

		case OLE_DODRAGDROP:
			DEBUG_CLIPRDR("info: OLE_DODRAGDROP");
			wf_do_drag_drop(clipboard);
			break;

		case OLE_DRAGOUT:
			wf_do_drag_out(clipboard);
			break;

		case OLE_EMPTYCLIPBOARD:
			DEBUG_CLIPRDR("info: OLE_EMPTYCLIPBOARD");
			if (!wf_empty_cliprdr_on_sta(clipboard, (UINT32)(UINT_PTR)lParam))
				DEBUG_CLIPRDR("OLE_EMPTYCLIPBOARD failed for connection %u",
					(UINT32)(UINT_PTR)lParam);
			break;

		case DELAYED_RENDERING:
			FORMAT_IDS *format_ids = (FORMAT_IDS *)lParam;
			if (!try_open_clipboard(clipboard->hwnd))
			{
				// failed to open clipboard
				free(format_ids->formats);
				free(format_ids);
				break;
			}

			for (UINT32 i = 0; i < format_ids->size; ++i)
			{
				if (cliprdr_send_data_request(format_ids->connID, clipboard, format_ids->formats[i]) != 0)
				{
					DEBUG_CLIPRDR("error: cliprdr_send_data_request failed.");
					continue;
				}

				if (!SetClipboardData(format_ids->formats[i], clipboard->hmem))
				{
					printf("SetClipboardData failed with 0x%x\n", GetLastError());
					DEBUG_CLIPRDR("SetClipboardData failed with 0x%x", GetLastError());

					if (clipboard->hmem)
					{
						GlobalFree(clipboard->hmem);
					}
				}
				/* SetClipboardData owns hmem on success; the failure path frees it above. */
				clipboard->hmem = NULL;
				clipboard->hmem_data_len = 0;
			}

			if (!CloseClipboard() && GetLastError())
			{
				// failed to close clipboard?
			}

			free(format_ids->formats);
			free(format_ids);
			break;

		default:
			break;
		}

		break;

	case WM_DESTROYCLIPBOARD:
		// to-do: clear clipboard data?
	case WM_ASKCBFORMATNAME:
	case WM_HSCROLLCLIPBOARD:
	case WM_PAINTCLIPBOARD:
	case WM_SIZECLIPBOARD:
	case WM_VSCROLLCLIPBOARD:
	default:
		return DefWindowProc(hWnd, Msg, wParam, lParam);
	}

	return 0;
}

static int create_cliprdr_window(wfClipboard *clipboard)
{
	WNDCLASSEX wnd_cls;
	ZeroMemory(&wnd_cls, sizeof(WNDCLASSEX));
	wnd_cls.cbSize = sizeof(WNDCLASSEX);
	wnd_cls.style = CS_OWNDC;
	wnd_cls.lpfnWndProc = cliprdr_proc;
	wnd_cls.cbClsExtra = 0;
	wnd_cls.cbWndExtra = 0;
	wnd_cls.hIcon = NULL;
	wnd_cls.hCursor = NULL;
	wnd_cls.hbrBackground = NULL;
	wnd_cls.lpszMenuName = NULL;
	wnd_cls.lpszClassName = _T("ClipboardHiddenMessageProcessor");
	wnd_cls.hInstance = GetModuleHandle(NULL);
	wnd_cls.hIconSm = NULL;
	RegisterClassEx(&wnd_cls);
	clipboard->hwnd =
		CreateWindowEx(WS_EX_LEFT, _T("ClipboardHiddenMessageProcessor"), _T("rdpclip"), 0, 0, 0, 0,
					   0, HWND_MESSAGE, NULL, GetModuleHandle(NULL), clipboard);

	if (!clipboard->hwnd)
	{
		DEBUG_CLIPRDR("error: CreateWindowEx failed with %x.", GetLastError());
		return -1;
	}

	return 0;
}

static DWORD WINAPI cliprdr_thread_func(LPVOID arg)
{
	int ret;
	MSG msg;
	BOOL mcode;
	wfClipboard *clipboard = (wfClipboard *)arg;
	OleInitialize(0);

	if ((ret = create_cliprdr_window(clipboard)) != 0)
	{
		OleUninitialize();
		DEBUG_CLIPRDR("error: create clipboard window failed.");
		return 0;
	}

	while ((mcode = GetMessage(&msg, 0, 0, 0)) != 0)
	{
		if (mcode == -1)
		{
			DEBUG_CLIPRDR("error: clipboard thread GetMessage failed.");
			break;
		}
		else
		{
			TranslateMessage(&msg);
			DispatchMessage(&msg);
		}
	}

	OleUninitialize();
	return 0;
}

static void clear_file_array(wfClipboard *clipboard)
{
	size_t i;

	if (!clipboard)
		return;

	/* clear file_names array */
	if (clipboard->file_names)
	{
		for (i = 0; i < clipboard->nFiles; i++)
		{
			free(clipboard->file_names[i]);
			clipboard->file_names[i] = NULL;
		}

		free(clipboard->file_names);
		clipboard->file_names = NULL;
	}

	/* clear fileDescriptor array */
	if (clipboard->fileDescriptor)
	{
		for (i = 0; i < clipboard->nFiles; i++)
		{
			free(clipboard->fileDescriptor[i]);
			clipboard->fileDescriptor[i] = NULL;
		}

		free(clipboard->fileDescriptor);
		clipboard->fileDescriptor = NULL;
	}

	clipboard->file_array_size = 0;
	clipboard->nFiles = 0;
	clipboard->first_file_index = (size_t)-1;
}

static BOOL wf_cliprdr_get_file_contents(WCHAR *file_name, BYTE *buffer, LONG positionLow,
										 LONG positionHigh, DWORD nRequested, DWORD *puSize)
{
	BOOL res = FALSE;
	HANDLE hFile = NULL;
	DWORD nGet, rc;

	if (!file_name || !buffer || !puSize)
	{
		printf("get file contents Invalid Arguments.\n");
		return FALSE;
	}

	hFile = CreateFileW(file_name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
						FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS, NULL);

	if (hFile == INVALID_HANDLE_VALUE)
		return FALSE;

	rc = SetFilePointer(hFile, positionLow, &positionHigh, FILE_BEGIN);

	if (rc == INVALID_SET_FILE_POINTER)
		goto error;

	if (!ReadFile(hFile, buffer, nRequested, &nGet, NULL))
	{
		DEBUG_CLIPRDR("ReadFile failed with 0x%08lX.", GetLastError());
		goto error;
	}

	res = TRUE;
error:
	if (hFile)
	{
		if (!CloseHandle(hFile))
			res = FALSE;
	}

	if (res)
		*puSize = nGet;

	return res;
}

static void wf_cliprdr_free_served_file_list(wfServedFileList *list)
{
	size_t i;

	if (list->file_names)
	{
		for (i = 0; i < list->nFiles; i++)
			free(list->file_names[i]);
		free(list->file_names);
	}
	free(list->file_sizes);
	free(list->connIDs);
	free(list->descriptors);
	ZeroMemory(list, sizeof(*list));
}

static BOOL wf_cliprdr_served_to(const wfServedFileList *list, UINT32 connID)
{
	size_t i;

	for (i = 0; i < list->nConnIDs; i++)
	{
		if (list->connIDs[i] == connID)
			return TRUE;
	}
	return FALSE;
}

static void wf_cliprdr_forget_served_file_lists(wfClipboard *clipboard)
{
	size_t i;

	for (i = 0; i < WF_CLIPRDR_SERVED_FILE_LISTS; i++)
		wf_cliprdr_free_served_file_list(&clipboard->served_file_lists[i]);
}

/* Whether a kept list has the current file_names and the same descriptors as dsc, apart
 * from the nonce in fgd[0].clsid. */
static BOOL wf_cliprdr_is_same_file_list(wfClipboard *clipboard, const wfServedFileList *list,
										 const FILEGROUPDESCRIPTORW *dsc, SIZE_T size)
{
	SIZE_T nonce_start = offsetof(FILEGROUPDESCRIPTORW, fgd) + offsetof(FILEDESCRIPTORW, clsid);
	SIZE_T nonce_end = nonce_start + sizeof(CLSID);
	size_t i;

	if (!list->file_names || list->nFiles != clipboard->nFiles ||
		list->descriptorsSize != size || size < nonce_end)
		return FALSE;
	for (i = 0; i < list->nFiles; i++)
	{
		if (!clipboard->file_names[i] || wcscmp(list->file_names[i], clipboard->file_names[i]) != 0)
			return FALSE;
	}
	return memcmp(list->descriptors, dsc, nonce_start) == 0 &&
		   memcmp(list->descriptors + nonce_end, (const BYTE *)dsc + nonce_end,
				  size - nonce_end) == 0;
}

/* Puts a nonce in fgd[0].clsid, which peers ignore without FD_CLSID. The list id hashes it,
 * so each copy gets its own id even when two copies have identical names, sizes and times
 * (the same file in two folders). Re-sending unchanged files keeps their nonce, and id. */
static void wf_cliprdr_stamp_file_list(wfClipboard *clipboard, FILEGROUPDESCRIPTORW *dsc,
									   SIZE_T size)
{
	size_t i;

	for (i = 0; i < WF_CLIPRDR_SERVED_FILE_LISTS; i++)
	{
		if (wf_cliprdr_is_same_file_list(clipboard, &clipboard->served_file_lists[i], dsc, size))
		{
			dsc->fgd[0].clsid =
				((const FILEGROUPDESCRIPTORW *)clipboard->served_file_lists[i].descriptors)
					->fgd[0]
					.clsid;
			return;
		}
	}
	if (FAILED(CoCreateGuid(&dsc->fgd[0].clsid)))
		ZeroMemory(&dsc->fgd[0].clsid, sizeof(CLSID));
}

static BOOL wf_cliprdr_copy_file_list(wfClipboard *clipboard, wfServedFileList *list,
									  const FILEGROUPDESCRIPTORW *dsc, SIZE_T size)
{
	size_t i;

	list->file_names = (WCHAR **)calloc(clipboard->nFiles, sizeof(WCHAR *));
	list->file_sizes = (UINT64 *)calloc(clipboard->nFiles, sizeof(UINT64));
	list->descriptors = (BYTE *)malloc(size);
	if (!list->file_names || !list->file_sizes || !list->descriptors)
		return FALSE;
	CopyMemory(list->descriptors, dsc, size);
	list->descriptorsSize = size;
	list->nFiles = clipboard->nFiles;
	for (i = 0; i < clipboard->nFiles; i++)
	{
		if (!clipboard->file_names[i] ||
			!(list->file_names[i] = _wcsdup(clipboard->file_names[i])))
			return FALSE;
		if (clipboard->fileDescriptor[i])
			list->file_sizes[i] = ((UINT64)clipboard->fileDescriptor[i]->nFileSizeHigh << 32) |
								  clipboard->fileDescriptor[i]->nFileSizeLow;
	}
	list->id = clipboard->file_list_id;
	list->first_file_index = clipboard->first_file_index;
	return TRUE;
}

/* One slot per list, shared by every connection it was sent to. A full table evicts the list
 * sent least recently, so a list a transfer has just started on is kept. */
static void wf_cliprdr_remember_served_file_list(wfClipboard *clipboard, UINT32 connID,
												 const FILEGROUPDESCRIPTORW *dsc, SIZE_T size)
{
	wfServedFileList *list = NULL;
	UINT32 *connIDs;
	size_t i;

	for (i = 0; i < WF_CLIPRDR_SERVED_FILE_LISTS; i++)
	{
		if (clipboard->served_file_lists[i].file_names &&
			clipboard->served_file_lists[i].id == clipboard->file_list_id)
		{
			list = &clipboard->served_file_lists[i];
			break;
		}
	}

	if (!list)
	{
		// An empty slot has last_served 0, so it is taken first.
		list = &clipboard->served_file_lists[0];
		for (i = 1; i < WF_CLIPRDR_SERVED_FILE_LISTS; i++)
		{
			if (clipboard->served_file_lists[i].last_served < list->last_served)
				list = &clipboard->served_file_lists[i];
		}
		wf_cliprdr_free_served_file_list(list);
		if (!wf_cliprdr_copy_file_list(clipboard, list, dsc, size))
		{
			wf_cliprdr_free_served_file_list(list);
			return;
		}
	}
	list->last_served = ++clipboard->served_file_list_seq;

	if (wf_cliprdr_served_to(list, connID))
		return;
	connIDs = (UINT32 *)realloc(list->connIDs, (list->nConnIDs + 1) * sizeof(UINT32));
	if (!connIDs)
		return;
	connIDs[list->nConnIDs++] = connID;
	list->connIDs = connIDs;
}

/* Reads like wf_cliprdr_get_file_contents, but only from the file the list was sent with: a
 * different size or last-write time means the path now names another file, and the read fails
 * rather than continuing a transfer with its bytes. */
static BOOL wf_cliprdr_get_served_file_contents(const WCHAR *file_name, const FILEDESCRIPTORW *dsc,
												BYTE *buffer, DWORD positionLow, DWORD positionHigh,
												DWORD nRequested, DWORD *puSize)
{
	BOOL res = FALSE;
	HANDLE hFile;
	LARGE_INTEGER size;
	LARGE_INTEGER position;
	FILETIME lastWrite;
	DWORD nGet;

	hFile = CreateFileW(file_name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
						FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS, NULL);
	if (hFile == INVALID_HANDLE_VALUE)
		return FALSE;

	if (GetFileSizeEx(hFile, &size) &&
		(UINT64)size.QuadPart == (((UINT64)dsc->nFileSizeHigh << 32) | dsc->nFileSizeLow) &&
		(!(dsc->dwFlags & FD_WRITESTIME) ||
		 (GetFileTime(hFile, NULL, NULL, &lastWrite) &&
		  CompareFileTime(&lastWrite, &dsc->ftLastWriteTime) == 0)))
	{
		position.LowPart = positionLow;
		position.HighPart = (LONG)positionHigh;
		if (SetFilePointerEx(hFile, position, NULL, FILE_BEGIN) &&
			ReadFile(hFile, buffer, nRequested, &nGet, NULL))
		{
			*puSize = nGet;
			res = TRUE;
		}
	}

	CloseHandle(hFile);
	return res;
}

/* Serves a request by path from the file list it names, if that list was sent to the same
 * connection. An unknown list fails the request rather than falling back to other files. */
static BOOL wf_cliprdr_read_served_file_list(wfClipboard *clipboard,
											 const CLIPRDR_FILE_CONTENTS_REQUEST *request,
											 BYTE *data, UINT32 cbRequested, DWORD *puSize)
{
	wfServedFileList *list = NULL;
	size_t i;

	for (i = 0; i < WF_CLIPRDR_SERVED_FILE_LISTS; i++)
	{
		if (clipboard->served_file_lists[i].file_names &&
			clipboard->served_file_lists[i].id == request->clipDataId &&
			wf_cliprdr_served_to(&clipboard->served_file_lists[i], request->connID))
		{
			list = &clipboard->served_file_lists[i];
			break;
		}
	}
	if (!list || request->listIndex >= list->nFiles)
		return FALSE;

	if (request->dwFlags == FILECONTENTS_SIZE)
	{
		CopyMemory(data, &list->file_sizes[request->listIndex], sizeof(UINT64));
		*puSize = sizeof(UINT64);
		return TRUE;
	}
	if (request->dwFlags != FILECONTENTS_RANGE)
		return FALSE;

	if (clipboard->context->HandleClipboardFiles &&
		request->listIndex == (UINT32)list->first_file_index &&
		request->nPositionLow == 0 && request->nPositionHigh == 0)
	{
		clipboard->context->HandleClipboardFiles(request->connID, list->nFiles, list->file_names);
	}
	return wf_cliprdr_get_served_file_contents(
		list->file_names[request->listIndex],
		&((const FILEGROUPDESCRIPTORW *)list->descriptors)->fgd[request->listIndex], data,
		request->nPositionLow, request->nPositionHigh, cbRequested, puSize);
}

/* path_name has a '\' at the end. e.g. c:\newfolder\, file_name is c:\newfolder\new.txt */
static FILEDESCRIPTORW *wf_cliprdr_get_file_descriptor(WCHAR *file_name, size_t pathLen)
{
	HANDLE hFile = NULL;
	FILEDESCRIPTORW *fd = NULL;
	fd = (FILEDESCRIPTORW *)calloc(1, sizeof(FILEDESCRIPTORW));

	if (!fd)
		return NULL;

	hFile = CreateFileW(file_name, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
						FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS, NULL);

	if (hFile == INVALID_HANDLE_VALUE)
	{
		free(fd);
		return NULL;
	}

	fd->dwFlags = FD_ATTRIBUTES | FD_WRITESTIME | FD_PROGRESSUI;
	fd->dwFileAttributes = GetFileAttributesW(file_name);
	if (fd->dwFileAttributes == INVALID_FILE_ATTRIBUTES)
	{
		// INVALID_FILE_ATTRIBUTES has FILE_ATTRIBUTE_DIRECTORY set, so the entry would go out as
		// an empty directory in place of the file.
		CloseHandle(hFile);
		free(fd);
		return NULL;
	}

	if (!GetFileTime(hFile, NULL, NULL, &fd->ftLastWriteTime))
	{
		fd->dwFlags &= ~FD_WRITESTIME;
	}

	// Announce the size in the file list. Without FD_FILESIZE the receiving side cannot
	// trust the size fields, so CliprdrStream_New() asks for each file's size with its own
	// FILECONTENTS_SIZE request and blocks on the reply. Those requests are made for every
	// entry up front, while the shell is inside IDataObject::GetData(), so the cost grows
	// with the number of files and not with their size.
	//
	// GetFileSize() reports failure as INVALID_FILE_SIZE, which cannot be told apart from a
	// genuine 4GB-1 file without GetLastError(). A directory gets no size: whatever the
	// handle FILE_FLAG_BACKUP_SEMANTICS lets us open above reports is not a file size. A
	// file whose size cannot be read is rejected rather than sent with the flag off: the
	// Unix receiver reads the size fields whether or not the flag is set, for compatibility
	// with older Windows senders, and would take the zero for an empty file.
	if ((fd->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0)
	{
		LARGE_INTEGER file_size = {0};

		if (!GetFileSizeEx(hFile, &file_size) || file_size.QuadPart < 0)
		{
			CloseHandle(hFile);
			free(fd);
			return NULL;
		}

		fd->nFileSizeLow = file_size.LowPart;
		fd->nFileSizeHigh = (DWORD)file_size.HighPart;
		fd->dwFlags |= FD_FILESIZE;
	}

	if ((wcslen(file_name + pathLen) + 1) > sizeof(fd->cFileName) / sizeof(fd->cFileName[0]))
	{
		// The file name is too long, which is not a normal case.
		// So we just return NULL.
		CloseHandle(hFile);
		free(fd);
		return NULL;
	}

	wcsncpy_s(fd->cFileName, sizeof(fd->cFileName) / sizeof(fd->cFileName[0]), file_name + pathLen, wcslen(file_name + pathLen) + 1);
	CloseHandle(hFile);

	return fd;
}

static BOOL wf_cliprdr_array_ensure_capacity(wfClipboard *clipboard)
{
	if (!clipboard)
		return FALSE;

	if (clipboard->nFiles == clipboard->file_array_size)
	{
		size_t new_size;
		FILEDESCRIPTORW **new_fd;
		WCHAR **new_name;
		new_size = (clipboard->file_array_size + 1) * 2;
		new_fd = (FILEDESCRIPTORW **)realloc(clipboard->fileDescriptor,
											 new_size * sizeof(FILEDESCRIPTORW *));

		if (new_fd)
			clipboard->fileDescriptor = new_fd;

		new_name = (WCHAR **)realloc(clipboard->file_names, new_size * sizeof(WCHAR *));

		if (new_name)
			clipboard->file_names = new_name;

		if (!new_fd || !new_name)
			return FALSE;

		clipboard->file_array_size = new_size;
	}

	return TRUE;
}

static BOOL wf_cliprdr_add_to_file_arrays(wfClipboard *clipboard, WCHAR *full_file_name,
										  size_t pathLen)
{
	if (!clipboard || clipboard->nFiles >= WF_CLIPRDR_MAX_STREAMS)
		return FALSE;

	if (!wf_cliprdr_array_ensure_capacity(clipboard))
		return FALSE;

	/* add to name array */
	// `MAX_PATH` is long enough for the file name.
	// So we just return FALSE if the file name is too long, which is not a normal case.
	if ((wcslen(full_file_name) + 1) > MAX_PATH)
		return FALSE;

	clipboard->file_names[clipboard->nFiles] = (LPWSTR)calloc(MAX_PATH, sizeof(WCHAR));

	if (!clipboard->file_names[clipboard->nFiles])
		return FALSE;

	wcsncpy_s(clipboard->file_names[clipboard->nFiles], MAX_PATH, full_file_name, wcslen(full_file_name) + 1);
	/* add to descriptor array */
	clipboard->fileDescriptor[clipboard->nFiles] =
		wf_cliprdr_get_file_descriptor(full_file_name, pathLen);

	if (!clipboard->fileDescriptor[clipboard->nFiles])
	{
		free(clipboard->file_names[clipboard->nFiles]);
		return FALSE;
	}

	// Receivers never read an empty file, so the audit waits for the first file with content.
	if ((clipboard->fileDescriptor[clipboard->nFiles]->dwFileAttributes &
		 FILE_ATTRIBUTE_DIRECTORY) == 0 &&
		(clipboard->fileDescriptor[clipboard->nFiles]->nFileSizeLow |
		 clipboard->fileDescriptor[clipboard->nFiles]->nFileSizeHigh) != 0 &&
		clipboard->first_file_index == (size_t)-1) {
		clipboard->first_file_index = clipboard->nFiles;
	}

	clipboard->nFiles++;
	return TRUE;
}

static BOOL wf_cliprdr_traverse_directory(wfClipboard *clipboard, WCHAR *Dir, size_t pathLen)
{
	HANDLE hFind;
	WCHAR DirSpec[MAX_PATH];
	WIN32_FIND_DATAW FindFileData;

	if (!clipboard || !Dir)
		return FALSE;

	if (wcslen(Dir) + 3 > MAX_PATH)
		return FALSE;
	StringCchCopyW(DirSpec, MAX_PATH, Dir);
	StringCchCatW(DirSpec, MAX_PATH, L"\\*");

	// hFind = FindFirstFile(DirSpec, &FindFileData);
	hFind = FindFirstFileW(DirSpec, &FindFileData);

	if (hFind == INVALID_HANDLE_VALUE)
	{
		// printf("FindFirstFile failed with 0x%x.\n", GetLastError());
		DEBUG_CLIPRDR("FindFirstFile failed with 0x%x.", GetLastError());
		return FALSE;
	}

	while (FindNextFileW(hFind, &FindFileData))
	{
		// if ((FindFileData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
		//         wcscmp(FindFileData.cFileName, _T(".")) == 0 ||
		//     wcscmp(FindFileData.cFileName, _T("..")) == 0)
		if ((FindFileData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
				wcscmp(FindFileData.cFileName, L".") == 0 ||
			wcscmp(FindFileData.cFileName, L"..") == 0)
		{
			continue;
		}

		if ((FindFileData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0)
		{
			WCHAR DirAdd[MAX_PATH];
			if (wcslen(Dir) + wcslen(FindFileData.cFileName) + 2 > MAX_PATH)
				goto fail;
			StringCchCopyW(DirAdd, MAX_PATH, Dir);
			StringCchCatW(DirAdd, MAX_PATH, L"\\");
			StringCchCatW(DirAdd, MAX_PATH, FindFileData.cFileName);

			if (!wf_cliprdr_add_to_file_arrays(clipboard, DirAdd, pathLen))
				goto fail;

			if (!wf_cliprdr_traverse_directory(clipboard, DirAdd, pathLen))
				goto fail;
		}
		else
		{
			WCHAR fileName[MAX_PATH];
			if (wcslen(Dir) + wcslen(FindFileData.cFileName) + 2 > MAX_PATH)
				goto fail;
			StringCchCopyW(fileName, MAX_PATH, Dir);
			StringCchCatW(fileName, MAX_PATH, L"\\");
			StringCchCatW(fileName, MAX_PATH, FindFileData.cFileName);

			if (!wf_cliprdr_add_to_file_arrays(clipboard, fileName, pathLen))
				goto fail;
		}
	}

	FindClose(hFind);
	return TRUE;

fail:
	FindClose(hFind);
	return FALSE;
}

static UINT wf_cliprdr_send_client_capabilities(wfClipboard *clipboard)
{
	CLIPRDR_CAPABILITIES capabilities;
	CLIPRDR_GENERAL_CAPABILITY_SET generalCapabilitySet;

	if (!clipboard || !clipboard->context)
		return ERROR_INTERNAL_ERROR;

	// Ignore ClientCapabilities for now
	if (!clipboard->context->ClientCapabilities)
	{
		return CHANNEL_RC_OK;
	}

	capabilities.connID = 0;
	capabilities.cCapabilitiesSets = 1;
	capabilities.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&(generalCapabilitySet);
	generalCapabilitySet.capabilitySetType = CB_CAPSTYPE_GENERAL;
	generalCapabilitySet.capabilitySetLength = 12;
	generalCapabilitySet.version = CB_CAPS_VERSION_2;
	generalCapabilitySet.generalFlags =
		CB_USE_LONG_FORMAT_NAMES | CB_STREAM_FILECLIP_ENABLED | CB_FILECLIP_NO_FILE_PATHS;
	return clipboard->context->ClientCapabilities(clipboard->context, &capabilities);
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT wf_cliprdr_monitor_ready(CliprdrClientContext *context,
									 const CLIPRDR_MONITOR_READY *monitorReady)
{
	UINT rc;
	wfClipboard *clipboard;

	if (!context || !monitorReady)
		return ERROR_INTERNAL_ERROR;

	clipboard = (wfClipboard *)context->Custom;
	if (!clipboard)
		return ERROR_INTERNAL_ERROR;

	clipboard->sync = TRUE;
	rc = wf_cliprdr_send_client_capabilities(clipboard);

	if (rc != CHANNEL_RC_OK)
		return rc;

	return rc;
	// Don't send format list here, because we don't want to paste files copied before the connection.
	// return cliprdr_send_format_list(clipboard, monitorReady->connID);
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT wf_cliprdr_server_capabilities(CliprdrClientContext *context,
										   const CLIPRDR_CAPABILITIES *capabilities)
{
	UINT32 index;
	CLIPRDR_CAPABILITY_SET *capabilitySet;
	wfClipboard *clipboard;

	if (!context || !capabilities ||
		capabilities->cCapabilitiesSets > 1 ||
		(capabilities->cCapabilitiesSets == 1 && !capabilities->capabilitySets))
		return ERROR_INTERNAL_ERROR;

	clipboard = (wfClipboard *)context->Custom;
	if (!clipboard)
		return ERROR_INTERNAL_ERROR;

	for (index = 0; index < capabilities->cCapabilitiesSets; index++)
	{
		capabilitySet = &(capabilities->capabilitySets[index]);

		if ((capabilitySet->capabilitySetType == CB_CAPSTYPE_GENERAL) &&
			(capabilitySet->capabilitySetLength >= CB_CAPSTYPE_GENERAL_LEN))
		{
			CLIPRDR_GENERAL_CAPABILITY_SET *generalCapabilitySet =
				(CLIPRDR_GENERAL_CAPABILITY_SET *)capabilitySet;
			clipboard->capabilities = generalCapabilitySet->generalFlags;
			break;
		}
	}

	return CHANNEL_RC_OK;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT wf_cliprdr_server_format_list(CliprdrClientContext *context,
										  const CLIPRDR_FORMAT_LIST *formatList)
{
	UINT rc = ERROR_INTERNAL_ERROR;
	UINT32 i;
	formatMapping *mapping;
	CLIPRDR_FORMAT *format;
	wfClipboard *clipboard = NULL;

	if (!context || !formatList)
		return ERROR_INTERNAL_ERROR;
	
	clipboard = (wfClipboard *)context->Custom;
	if (!clipboard)
		return ERROR_INTERNAL_ERROR;

	if (formatList->numFormats == 1 && formatList->formats && formatList->formats[0].formatName &&
	    strncmp(formatList->formats[0].formatName, RUSTDESK_DRAG_OUT_REQUEST_NAME,
	            sizeof(RUSTDESK_DRAG_OUT_REQUEST_NAME)) == 0)
	{
		/* Not a clipboard change: the peer asks for the files being dragged here. */
		wf_dd_log("drag out request received");
		if (PostMessage(clipboard->hwnd, WM_CLIPRDR_MESSAGE, OLE_DRAGOUT,
		                (LPARAM)formatList->connID))
			return CHANNEL_RC_OK;
		return ERROR_INTERNAL_ERROR;
	}

	AcquireSRWLockExclusive(&clipboard->format_map_lock);
	if (!clear_format_map(clipboard))
		goto unlock_fail;
	clipboard->copied = FALSE;

	if (formatList->numFormats > WF_CLIPRDR_MAX_FORMATS)
		goto fail;

	if (formatList->numFormats > 0 && !formatList->formats)
		goto fail;

	if (!map_ensure_capacity(clipboard, formatList->numFormats))
		goto fail;

	clipboard->copied = TRUE;
	InterlockedExchange(&clipboard->drag_drop_pending, 0);
	for (i = 0; i < formatList->numFormats; i++)
	{
		if (formatList->formats[i].formatName &&
			strncmp(formatList->formats[i].formatName, RUSTDESK_DRAG_DROP_FORMAT_NAME,
			        sizeof(RUSTDESK_DRAG_DROP_FORMAT_NAME)) == 0)
		{
			InterlockedExchange(&clipboard->drag_drop_pending, 1);
			wf_dd_log("format list with drag and drop marker received, %u formats",
			          formatList->numFormats);
		}
	}

	for (i = 0; i < formatList->numFormats; i++)
	{
		format = &(formatList->formats[i]);
		mapping = &(clipboard->format_mappings[i]);
		/* Do not validate the peer-provided formatId as a Windows registered format.
		 * It is only a remote protocol ID used when requesting data from the peer.
		 * For named formats, RegisterClipboardFormatW creates the local Windows
		 * clipboard ID below, and that local ID is checked before publishing. */
		mapping->remote_format_id = format->formatId;

		if (format->formatName)
		{
			size_t name_len;
			int size;

			if (!wf_cliprdr_bounded_strlen(format->formatName,
			                               WF_CLIPRDR_MAX_FORMAT_NAME_UTF8_BYTES, &name_len))
			{
				goto fail;
			}

			if (name_len == 0)
			{
				goto fail;
			}

			size = MultiByteToWideChar(CP_UTF8, 0, format->formatName, (int)name_len,
			                           NULL, 0);
			if (size <= 0)
			{
				goto fail;
			}

			if ((UINT)size > WF_CLIPRDR_MAX_FORMAT_NAME_WCHARS)
			{
				goto fail;
			}

			mapping->name = calloc((size_t)size + 1, sizeof(WCHAR));
			if (!mapping->name)
			{
				goto fail;
			}

			if (MultiByteToWideChar(CP_UTF8, 0, format->formatName, (int)name_len,
			                        mapping->name, size) != size)
			{
				free(mapping->name);
				mapping->name = NULL;
				goto fail;
			}

			mapping->local_format_id = RegisterClipboardFormatW((LPWSTR)mapping->name);
			if (mapping->local_format_id == 0)
			{
				goto fail;
			}
		}
		else
		{
			mapping->name = NULL;
			mapping->local_format_id = mapping->remote_format_id;
		}

		clipboard->map_size++;
	}
	ReleaseSRWLockExclusive(&clipboard->format_map_lock);

	if (clipboard->drag_drop_pending)
		wf_dd_log("drag and drop: file formats %s, files enabled %d",
		          file_transferring(clipboard) ? "present" : "missing", (int)context->EnableFiles);
	if (file_transferring(clipboard))
	{
		if (context->EnableFiles)
		{
			UINT32 *p_conn_id = (UINT32 *)calloc(1, sizeof(UINT32));
			if (p_conn_id) {
				*p_conn_id = formatList->connID;
				if (PostMessage(clipboard->hwnd, WM_CLIPRDR_MESSAGE, OLE_SETCLIPBOARD, p_conn_id))
					rc = CHANNEL_RC_OK;
				else
					free(p_conn_id);
			}
		}
		else
		{
			rc = CHANNEL_RC_OK;
		}
	}
	else
	{
		if (context->EnableOthers)
		{
			if (!try_open_clipboard(clipboard->hwnd))
				return CHANNEL_RC_OK; /* Ignore, other app holding clipboard */

			if (EmptyClipboard())
			{
				// Modified: do not apply delayed rendering
				// for (i = 0; i < (UINT32)clipboard->map_size; i++)
				//    SetClipboardData(clipboard->format_mappings[i].local_format_id, NULL);

				FORMAT_IDS *format_ids = (FORMAT_IDS *)calloc(1, sizeof(FORMAT_IDS));
				if (format_ids)
				{
					format_ids->connID = formatList->connID;
					format_ids->size = (UINT32)clipboard->map_size;
					format_ids->formats = (UINT32 *)calloc(format_ids->size, sizeof(UINT32));
					if (format_ids->formats)
					{
						for (i = 0; i < format_ids->size; ++i)
						{
							format_ids->formats[i] = clipboard->format_mappings[i].local_format_id;
						}
						if (PostMessage(clipboard->hwnd, WM_CLIPRDR_MESSAGE, DELAYED_RENDERING, format_ids))
						{
							rc = CHANNEL_RC_OK;
						}
						else
						{
							free(format_ids->formats);
							free(format_ids);
							rc = ERROR_INTERNAL_ERROR;
						}
					}
					else
					{
						free(format_ids);
						rc = ERROR_INTERNAL_ERROR;
					}
				}
				else
				{
					rc = ERROR_INTERNAL_ERROR;
				}
			}

			if (!CloseClipboard() && GetLastError())
				return ERROR_INTERNAL_ERROR;
		}
		else
		{
			rc = CHANNEL_RC_OK;
		}
	}

	return rc;

fail:
	clear_format_map(clipboard);
unlock_fail:
	clipboard->copied = FALSE;
	ReleaseSRWLockExclusive(&clipboard->format_map_lock);
	return ERROR_INTERNAL_ERROR;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_format_list_response(CliprdrClientContext *context,
									   const CLIPRDR_FORMAT_LIST_RESPONSE *formatListResponse)
{
	(void)context;

	if (!formatListResponse)
		return ERROR_INTERNAL_ERROR;

	if (formatListResponse->msgFlags != CB_RESPONSE_OK)
		return E_FAIL;

	return CHANNEL_RC_OK;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_lock_clipboard_data(CliprdrClientContext *context,
									  const CLIPRDR_LOCK_CLIPBOARD_DATA *lockClipboardData)
{
	(void)context;
	(void)lockClipboardData;
	return CHANNEL_RC_OK;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_unlock_clipboard_data(CliprdrClientContext *context,
										const CLIPRDR_UNLOCK_CLIPBOARD_DATA *unlockClipboardData)
{
	(void)context;
	(void)unlockClipboardData;
	return CHANNEL_RC_OK;
}

static BOOL wf_cliprdr_process_filename(wfClipboard *clipboard, WCHAR *wFileName, size_t str_len)
{
	size_t pathLen;
	size_t offset = str_len;

	if (!clipboard || !wFileName)
		return FALSE;

	/* find the last '\' in full file name */
	while (offset > 0)
	{
		if (wFileName[offset] == L'\\')
			break;
		else
			offset--;
	}

	pathLen = offset + 1;

	if (!wf_cliprdr_add_to_file_arrays(clipboard, wFileName, pathLen))
		return FALSE;

	if ((clipboard->fileDescriptor[clipboard->nFiles - 1]->dwFileAttributes &
		 FILE_ATTRIBUTE_DIRECTORY) != 0)
	{
		/* this is a directory */
		if (!wf_cliprdr_traverse_directory(clipboard, wFileName, pathLen))
			return FALSE;
	}

	return TRUE;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_format_data_request(CliprdrClientContext *context,
									  const CLIPRDR_FORMAT_DATA_REQUEST *formatDataRequest)
{
	UINT rc = ERROR_SUCCESS;
	size_t size = 0;
	void *buff = NULL;
	char *globlemem = NULL;
	HANDLE hClipdata = NULL;
	UINT32 requestedFormatId;
	CLIPRDR_FORMAT_DATA_RESPONSE response;
	wfClipboard *clipboard;

	if (!context || !formatDataRequest)
	{
		return ERROR_INTERNAL_ERROR;
	}

	clipboard = (wfClipboard *)context->Custom;

	if (!clipboard || !clipboard->context ||
		!clipboard->context->ClientFormatDataResponse)
	{
		return ERROR_INTERNAL_ERROR;
	}

	requestedFormatId = formatDataRequest->requestedFormatId;

	if (requestedFormatId == RegisterClipboardFormat(CFSTR_FILEDESCRIPTORW))
	{
		size_t len;
		size_t i;
		SIZE_T dropFilesSize;
		SIZE_T remaining;
		WCHAR *wFileName;
		HRESULT result;
		BOOL fileListValid = FALSE;
		LPDATAOBJECT dataObj;
		FORMATETC format_etc;
		STGMEDIUM stg_medium;
		DROPFILES *dropFiles;
		FILEGROUPDESCRIPTORW *groupDsc;
		clipboard->file_list_seq = GetClipboardSequenceNumber();
		clipboard->file_list_id = 0;
		result = OleGetClipboard(&dataObj);

		if (FAILED(result))
		{
			rc = ERROR_INTERNAL_ERROR;
			goto exit;
		}

		ZeroMemory(&format_etc, sizeof(FORMATETC));
		ZeroMemory(&stg_medium, sizeof(STGMEDIUM));
		/* get DROPFILES struct from OLE */
		format_etc.cfFormat = CF_HDROP;
		format_etc.tymed = TYMED_HGLOBAL;
		format_etc.dwAspect = 1;
		format_etc.lindex = -1;
		result = IDataObject_GetData(dataObj, &format_etc, &stg_medium);

		if (FAILED(result))
		{
			IDataObject_Release(dataObj);
			rc = ERROR_INTERNAL_ERROR;
			goto exit;
		}

		dropFiles = (DROPFILES *)GlobalLock(stg_medium.hGlobal);

		if (!dropFiles)
		{
			clear_file_array(clipboard);
			ReleaseStgMedium(&stg_medium);
			IDataObject_Release(dataObj);
			rc = ERROR_INTERNAL_ERROR;
			goto exit;
		}

		clear_file_array(clipboard);
		/* HGLOBAL layout:
		 * [DROPFILES header][optional padding][double-NUL-terminated file list]
		 * ^ offset 0                          ^ byte offset pFiles
		 * pFiles is an offset, not a pointer:
		 * https://learn.microsoft.com/en-us/windows/win32/api/shlobj_core/ns-shlobj_core-dropfiles
		 * Keep remaining in bytes, parse within the HGLOBAL bounds, and accept only
		 * after the empty terminator is found. */
		dropFilesSize = GlobalSize(stg_medium.hGlobal);
		if (dropFilesSize >= sizeof(DROPFILES) &&
			dropFiles->pFiles >= sizeof(DROPFILES) &&
			(SIZE_T)dropFiles->pFiles < dropFilesSize)
		{
			remaining = dropFilesSize - dropFiles->pFiles;
			if (dropFiles->fWide && (dropFiles->pFiles % sizeof(WCHAR)) == 0)
			{
				wFileName = (WCHAR *)((BYTE *)dropFiles + dropFiles->pFiles);
				while (remaining >= sizeof(WCHAR))
				{
					if (FAILED(StringCchLengthW(
							wFileName, remaining / sizeof(WCHAR), &len)))
						break;
					if (len == 0)
					{
						fileListValid = TRUE;
						break;
					}
					if (!wf_cliprdr_process_filename(clipboard, wFileName, len))
						break;
					wFileName += len + 1;
					remaining -= (len + 1) * sizeof(WCHAR);
				}
			}
			else if (!dropFiles->fWide)
			{
				char *name = (char *)dropFiles + dropFiles->pFiles;
				while (remaining > 0)
				{
					int wideLen;
					if (FAILED(StringCchLengthA(name, remaining, &len)))
						break;
					if (len == 0)
					{
						fileListValid = TRUE;
						break;
					}
					wideLen = MultiByteToWideChar(
						CP_ACP, MB_COMPOSITE, name, (int)len, NULL, 0);
					if (wideLen <= 0)
						break;
					wFileName = (WCHAR *)calloc((size_t)wideLen + 1, sizeof(WCHAR));
					if (!wFileName)
						break;
					if (MultiByteToWideChar(CP_ACP, MB_COMPOSITE, name,
							(int)len, wFileName, wideLen) != wideLen ||
						!wf_cliprdr_process_filename(
							clipboard, wFileName, (size_t)wideLen))
					{
						free(wFileName);
						break;
					}
					free(wFileName);
					name += len + 1;
					remaining -= len + 1;
				}
			}
		}

		GlobalUnlock(stg_medium.hGlobal);
		ReleaseStgMedium(&stg_medium);
		if (!fileListValid)
		{
			clear_file_array(clipboard);
			IDataObject_Release(dataObj);
			rc = ERROR_INTERNAL_ERROR;
			goto exit;
		}
		if (clipboard->nFiles == 0 ||
			clipboard->nFiles > WF_CLIPRDR_MAX_STREAMS)
		{
			IDataObject_Release(dataObj);
			rc = ERROR_INTERNAL_ERROR;
			goto exit;
		}
		/* FILEGROUPDESCRIPTORW has a variable-length fgd[] tail. */
		size = offsetof(FILEGROUPDESCRIPTORW, fgd) +
			clipboard->nFiles * sizeof(FILEDESCRIPTORW);
		groupDsc = (FILEGROUPDESCRIPTORW *)calloc(1, size);

		if (groupDsc)
		{
			groupDsc->cItems = (UINT)clipboard->nFiles;

			for (i = 0; i < clipboard->nFiles; i++)
			{
				if (clipboard->fileDescriptor[i])
					groupDsc->fgd[i] = *clipboard->fileDescriptor[i];
			}

			buff = groupDsc;
			rc = ERROR_SUCCESS;
			wf_cliprdr_stamp_file_list(clipboard, groupDsc, size);
			clipboard->file_list_id = wf_cliprdr_file_list_id((const BYTE *)groupDsc, size);
			wf_cliprdr_remember_served_file_list(clipboard, formatDataRequest->connID, groupDsc,
												 size);
		}
		else
		{
			size = 0;
			rc = CHANNEL_RC_NO_MEMORY;
		}

		IDataObject_Release(dataObj);
	}
	else
	{
		/* Ignore if other app is holding the clipboard */
		if (try_open_clipboard(clipboard->hwnd))
		{
			hClipdata = GetClipboardData(requestedFormatId);

			if (!hClipdata)
			{
				CloseClipboard();
				{
					rc = ERROR_INTERNAL_ERROR;
					goto exit;
				}
			}
			else
			{
				globlemem = (char *)GlobalLock(hClipdata);
				if (!globlemem)
				{
					CloseClipboard();
					rc = ERROR_INTERNAL_ERROR;
					goto exit;
				}
				size = GlobalSize(hClipdata);
				if (!wf_cliprdr_format_data_size_valid(size))
				{
					GlobalUnlock(hClipdata);
					CloseClipboard();
					rc = ERROR_INTERNAL_ERROR;
					goto exit;
				}
				buff = malloc(size);
				if (buff)
				{
					CopyMemory(buff, globlemem, size);
					rc = ERROR_SUCCESS;
				}
				else
				{
					rc = ERROR_INTERNAL_ERROR;
				}
				GlobalUnlock(hClipdata);
				CloseClipboard();
			}
		}
		else
		{
			rc = ERROR_INTERNAL_ERROR;
		}
	}

exit:
	if (rc != ERROR_SUCCESS)
		size = 0;

	if (rc == ERROR_SUCCESS)
	{
		response.msgFlags = CB_RESPONSE_OK;
	}
	else
	{
		response.msgFlags = CB_RESPONSE_FAIL;
	}
	response.connID = formatDataRequest->connID;
	response.dataLen = (UINT32)size;
	response.requestedFormatData = (BYTE *)buff;
	if (ERROR_SUCCESS != clipboard->context->ClientFormatDataResponse(clipboard->context, &response))
	{
		// CAUTION: if failed to send, server will wait a long time, default 30 seconds.
	}

	if (buff)
	{
		free(buff);
	}
	return rc;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_format_data_response(CliprdrClientContext *context,
									   const CLIPRDR_FORMAT_DATA_RESPONSE *formatDataResponse)
{
	UINT rc = ERROR_INTERNAL_ERROR;
	BYTE *data;
	HANDLE hMem;
	wfClipboard *clipboard = NULL;

	do
	{
		if (!context || !formatDataResponse)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		clipboard = (wfClipboard *)context->Custom;
		if (!clipboard)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}
		AcquireSRWLockExclusive(&clipboard->format_data_lock);
		if (!clipboard->format_data_pending ||
			clipboard->format_data_conn_id != formatDataResponse->connID)
		{
			ReleaseSRWLockExclusive(&clipboard->format_data_lock);
			return ERROR_INVALID_DATA;
		}
		clipboard->format_data_pending = FALSE;
		clipboard->hmem = NULL;
		clipboard->hmem_data_len = 0;

		if (formatDataResponse->msgFlags != CB_RESPONSE_OK)
		{
			// BOOL emptyRes = wf_do_empty_cliprdr((wfClipboard *)context->custom);
			// (void)emptyRes;
			rc = E_FAIL;
			break;
		}

		if (formatDataResponse->dataLen > 0 &&
			!formatDataResponse->requestedFormatData)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		hMem = GlobalAlloc(GMEM_MOVEABLE, formatDataResponse->dataLen);
		if (!hMem)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		data = (BYTE *)GlobalLock(hMem);
		if (!data)
		{
			GlobalFree(hMem);
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		CopyMemory(data, formatDataResponse->requestedFormatData, formatDataResponse->dataLen);

		if (!GlobalUnlock(hMem) && GetLastError())
		{
			GlobalFree(hMem);
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		clipboard->hmem_data_len = formatDataResponse->dataLen;
		clipboard->hmem = hMem;
		rc = CHANNEL_RC_OK;
	} while (0);

	if (!clipboard)
		return rc;
	if (!SetEvent(clipboard->formatDataRespEvent))
	{
		// If failed to set event, set flag to indicate the event is received.
		DEBUG_CLIPRDR("wf_cliprdr_server_format_data_response(), SetEvent failed with 0x%x", GetLastError());
		clipboard->formatDataRespReceived = TRUE;
		rc = ERROR_INTERNAL_ERROR;
	}
	ReleaseSRWLockExclusive(&clipboard->format_data_lock);
	return rc;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_file_contents_request(CliprdrClientContext *context,
										const CLIPRDR_FILE_CONTENTS_REQUEST *fileContentsRequest)
{
	DWORD uSize = 0;
	BYTE *pData = NULL;
	HRESULT hRet = S_OK;
	FORMATETC vFormatEtc;
	LPDATAOBJECT pDataObj = NULL;
	STGMEDIUM vStgMedium;
	BOOL bIsStreamFile = TRUE;
	static LPSTREAM pStreamStc = NULL;
	static UINT32 uStreamIdStc = 0;
	static UINT32 uConnIdStc = 0;
	wfClipboard *clipboard;
	UINT rc = ERROR_INTERNAL_ERROR;
	UINT sRc;
	UINT32 cbRequested;

	if (!context || !fileContentsRequest)
	{
		return ERROR_INTERNAL_ERROR;
	}

	clipboard = (wfClipboard *)context->Custom;

	if (!clipboard || !clipboard->context ||
		!clipboard->context->ClientFileContentsResponse)
	{
		return ERROR_INTERNAL_ERROR;
	}

	// Refuse an unknown request type, or a range over the cap, before allocating for it. Clients
	// of this version split larger reads; an older Windows client reading more in one
	// IStream::Read fails, as with unix owners.
	if ((fileContentsRequest->dwFlags != FILECONTENTS_SIZE &&
		 fileContentsRequest->dwFlags != FILECONTENTS_RANGE) ||
		(fileContentsRequest->dwFlags == FILECONTENTS_RANGE &&
		 fileContentsRequest->cbRequested > WF_CLIPRDR_MAX_RANGE_READ))
	{
		ZeroMemory(&vStgMedium, sizeof(STGMEDIUM)); // read at exit
		goto exit;
	}

	// If the clipboard is set by the instance, or the file descriptor is from remote,
	// we should not process the request.
	// Because this may be the following cases:
	// 1. `A` -> `B`, `C`
	// 2. Copy in `A`
	// 3. Copy in `B`
	// 4. Paste in `C`
	// In this case, `C` should not get the file content from `A`. The clipboard is set by `B`.
	//
	// Or
	// 1. `B` -> `A` -> `C`
	// 2. Copy in `A`
	// 2. Copy in `B`
	// 3. Paste in `C`
	// In this case, `C` should not get the file content from `A`. The clipboard is set by `B`.
	//
	// We can simply notify `C` to clear the clipboard when `A` received copy message from `B`,
	// if connections are in the same process.
	// But if connections are in different processes, it is not easy to notify the other process.
	// So we just ignore the request from `C` in this case.
	if (is_set_by_instance(clipboard) || is_file_descriptor_from_remote()) {
		rc = ERROR_INTERNAL_ERROR;
		goto exit;
	}

	// A stream whose list is no longer the current one reads by path from the list it came from.
	// Only lists sent to this connection are served.
	if (fileContentsRequest->haveClipDataId &&
		fileContentsRequest->clipDataId != clipboard->file_list_id)
	{
		ZeroMemory(&vStgMedium, sizeof(STGMEDIUM)); // read at exit
		cbRequested = fileContentsRequest->dwFlags == FILECONTENTS_SIZE
						  ? sizeof(UINT64)
						  : fileContentsRequest->cbRequested;
		pData = (BYTE *)calloc(1, cbRequested);
		if (pData && wf_cliprdr_read_served_file_list(clipboard, fileContentsRequest, pData,
													  cbRequested, &uSize))
			rc = CHANNEL_RC_OK;
		goto exit;
	}

	cbRequested = fileContentsRequest->cbRequested;
	if (fileContentsRequest->dwFlags == FILECONTENTS_SIZE)
		cbRequested = sizeof(UINT64);

	pData = (BYTE *)calloc(1, cbRequested);

	if (!pData)
	{
		rc = ERROR_INTERNAL_ERROR;
		goto exit;
	}

	hRet = OleGetClipboard(&pDataObj);

	if (FAILED(hRet))
	{
		printf("filecontents: get ole clipboard failed.\n");
		rc = ERROR_INTERNAL_ERROR;
		goto exit;
	}

	ZeroMemory(&vFormatEtc, sizeof(FORMATETC));
	ZeroMemory(&vStgMedium, sizeof(STGMEDIUM));
	vFormatEtc.cfFormat = RegisterClipboardFormat(CFSTR_FILECONTENTS);
	vFormatEtc.tymed = TYMED_ISTREAM;
	vFormatEtc.dwAspect = 1;
	vFormatEtc.lindex = fileContentsRequest->listIndex;
	vFormatEtc.ptd = NULL;

	if (GetClipboardSequenceNumber() != clipboard->file_list_seq)
	{
		// The clipboard changed after the peer got its file list. The live FileContents
		// belongs to the new copy, so reading it would splice another file into this one.
		bIsStreamFile = FALSE;
	}
	else if ((uStreamIdStc != fileContentsRequest->streamId) ||
		(uConnIdStc != fileContentsRequest->connID) || !pStreamStc)
	{
		LPENUMFORMATETC pEnumFormatEtc;
		ULONG CeltFetched;
		FORMATETC vFormatEtc2;

		if (pStreamStc)
		{
			IStream_Release(pStreamStc);
			pStreamStc = NULL;
		}

		bIsStreamFile = FALSE;
		hRet = IDataObject_EnumFormatEtc(pDataObj, DATADIR_GET, &pEnumFormatEtc);

		if (hRet == S_OK)
		{
			do
			{
				hRet = IEnumFORMATETC_Next(pEnumFormatEtc, 1, &vFormatEtc2, &CeltFetched);

				if (hRet == S_OK)
				{
					if (vFormatEtc2.cfFormat == RegisterClipboardFormat(CFSTR_FILECONTENTS))
					{
						hRet = IDataObject_GetData(pDataObj, &vFormatEtc, &vStgMedium);

						if (hRet == S_OK)
						{
							pStreamStc = vStgMedium.pstm;
							uStreamIdStc = fileContentsRequest->streamId;
							uConnIdStc = fileContentsRequest->connID;
							bIsStreamFile = TRUE;
						}

						break;
					}
				}
			} while (hRet == S_OK);
		}
	}

	if (bIsStreamFile == TRUE)
	{
		if (fileContentsRequest->dwFlags == FILECONTENTS_SIZE)
		{
			STATSTG vStatStg;
			ZeroMemory(&vStatStg, sizeof(STATSTG));
			hRet = IStream_Stat(pStreamStc, &vStatStg, STATFLAG_NONAME);

			if (hRet == S_OK)
			{
				*((UINT32 *)&pData[0]) = vStatStg.cbSize.LowPart;
				*((UINT32 *)&pData[4]) = vStatStg.cbSize.HighPart;
				uSize = cbRequested;
			}
		}
		else if (fileContentsRequest->dwFlags == FILECONTENTS_RANGE)
		{
			LARGE_INTEGER dlibMove;
			ULARGE_INTEGER dlibNewPosition;

			if (clipboard->context->HandleClipboardFiles && clipboard->nFiles > 0 &&
				fileContentsRequest->listIndex == (UINT32)clipboard->first_file_index &&
				fileContentsRequest->nPositionLow == 0 &&
				fileContentsRequest->nPositionHigh == 0) {
				clipboard->context->HandleClipboardFiles(fileContentsRequest->connID, clipboard->nFiles, clipboard->file_names);
			}

			dlibMove.HighPart = fileContentsRequest->nPositionHigh;
			dlibMove.LowPart = fileContentsRequest->nPositionLow;
			hRet = IStream_Seek(pStreamStc, dlibMove, STREAM_SEEK_SET, &dlibNewPosition);

			if (FAILED(hRet))
				goto exit;
			hRet = IStream_Read(pStreamStc, pData, cbRequested, (PULONG)&uSize);
			if (FAILED(hRet) || uSize > cbRequested)
				goto exit;
		}
	}
	else
	{
		if (fileContentsRequest->dwFlags == FILECONTENTS_SIZE)
		{
			if (clipboard->nFiles <= fileContentsRequest->listIndex)
			{
				rc = ERROR_INTERNAL_ERROR;
				goto exit;
			}
			*((UINT32 *)&pData[0]) =
				clipboard->fileDescriptor[fileContentsRequest->listIndex]->nFileSizeLow;
			*((UINT32 *)&pData[4]) =
				clipboard->fileDescriptor[fileContentsRequest->listIndex]->nFileSizeHigh;
			uSize = cbRequested;
		}
		else if (fileContentsRequest->dwFlags == FILECONTENTS_RANGE)
		{
			BOOL bRet;
			if (clipboard->nFiles <= fileContentsRequest->listIndex)
			{
				rc = ERROR_INTERNAL_ERROR;
				goto exit;
			}

			if (clipboard->context->HandleClipboardFiles && clipboard->nFiles > 0 &&
				fileContentsRequest->listIndex == (UINT32)clipboard->first_file_index &&
				fileContentsRequest->nPositionLow == 0 &&
				fileContentsRequest->nPositionHigh == 0) {
				clipboard->context->HandleClipboardFiles(fileContentsRequest->connID, clipboard->nFiles, clipboard->file_names);
			}
			bRet = wf_cliprdr_get_file_contents(
				clipboard->file_names[fileContentsRequest->listIndex], pData,
				fileContentsRequest->nPositionLow, fileContentsRequest->nPositionHigh, cbRequested,
				&uSize);

			if (bRet == FALSE)
			{
				printf("get file contents failed.\n");
				uSize = 0;
				rc = ERROR_INTERNAL_ERROR;
				goto exit;
			}
		}
	}

	rc = CHANNEL_RC_OK;
exit:

	if (pDataObj)
		IDataObject_Release(pDataObj);

	// https://learn.microsoft.com/en-us/windows/win32/api/objidl/nf-objidl-idataobject-getdata#:~:text=value%20of%20its-,pUnkForRelease,-member.%20If%20pUnkForRelease
	if (pStreamStc && vStgMedium.pUnkForRelease == NULL)
	{
		IStream_Release(pStreamStc);
		pStreamStc = NULL;
	}

	if (rc != CHANNEL_RC_OK)
	{
		uSize = 0;
	}

	if (uSize == 0)
	{
		if (pData)
		{
			free(pData);
			pData = NULL;
		}
	}

	sRc =
		cliprdr_send_response_filecontents(
			clipboard,
			fileContentsRequest->connID,
			rc == CHANNEL_RC_OK ? CB_RESPONSE_OK : CB_RESPONSE_FAIL,
			fileContentsRequest->streamId,
			uSize,
			pData);

	if (pData)
	{
		free(pData);
	}

	// if (sRc != CHANNEL_RC_OK)
	//     return sRc;

	return rc;
}

/**
 * Function description
 *
 * @return 0 on success, otherwise a Win32 error code
 */
static UINT
wf_cliprdr_server_file_contents_response(CliprdrClientContext *context,
										 const CLIPRDR_FILE_CONTENTS_RESPONSE *fileContentsResponse)
{
	wfClipboard *clipboard = NULL;
	UINT rc = ERROR_INTERNAL_ERROR;

	do
	{
		if (!context || !fileContentsResponse)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		clipboard = (wfClipboard *)context->Custom;
		if (!clipboard)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}
		if (fileContentsResponse->connID != clipboard->req_f_conn_id_expected ||
			fileContentsResponse->streamId != clipboard->req_f_stream_id_expected)
			return CHANNEL_RC_OK;
		clipboard->req_fsize = 0;
		clipboard->req_fdata = NULL;

		if (fileContentsResponse->msgFlags != CB_RESPONSE_OK)
		{
			rc = E_FAIL;
			break;
		}
		if (fileContentsResponse->cbRequested > 0 &&
			!fileContentsResponse->requestedData)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}
		if (fileContentsResponse->cbRequested > clipboard->req_fsize_expected)
		{
			rc = ERROR_INVALID_DATA;
			break;
		}

		clipboard->req_fsize = fileContentsResponse->cbRequested;
		/*
		 * Keep the zero-size allocation: supported Windows builds use the Microsoft
		 * CRT, where malloc(0) returns a valid pointer. wait_response_event() also
		 * uses a non-NULL req_fdata to recognize a successful zero-byte response.
		 * The Rust FFI derives requestedData and cbRequested from the same Vec, so a
		 * nonzero length cannot have a NULL data pointer on the normal call path.
		 */
		clipboard->req_fdata = (char *)malloc(fileContentsResponse->cbRequested);
		if (!clipboard->req_fdata)
		{
			rc = ERROR_INTERNAL_ERROR;
			break;
		}

		CopyMemory(clipboard->req_fdata, fileContentsResponse->requestedData,
				   fileContentsResponse->cbRequested);

		rc = CHANNEL_RC_OK;
	} while (0);

	if (!clipboard)
		return rc;
	if (!SetEvent(clipboard->req_fevent))
	{
		// If failed to set event, set flag to indicate the event is received.
		DEBUG_CLIPRDR("wf_cliprdr_server_file_contents_response(), SetEvent failed with 0x%x", GetLastError());
		clipboard->req_f_received = TRUE;
	}
	return rc;
}

BOOL is_set_by_instance(wfClipboard *clipboard)
{
	IDataObject *data_obj = NULL;
	BOOL is_current;

	if (!clipboard)
		return FALSE;
	if (GetClipboardOwner() == clipboard->hwnd)
		return TRUE;
	if (WaitForSingleObject(clipboard->data_obj_mutex, INFINITE) != WAIT_OBJECT_0)
		return FALSE;
	/* OLE_SETCLIPBOARD may replace data_obj after the mutex is released, so keep
	 * a temporary COM reference for the OLE call below. */
	data_obj = clipboard->data_obj;
	if (data_obj)
		IDataObject_AddRef(data_obj);
	if (!ReleaseMutex(clipboard->data_obj_mutex))
	{
		if (data_obj)
			IDataObject_Release(data_obj);
		return FALSE;
	}
	if (!data_obj)
		return FALSE;
	is_current = OleIsCurrentClipboard(data_obj) == S_OK;
	IDataObject_Release(data_obj);
	return is_current;
}

BOOL is_file_descriptor_from_remote()
{
	UINT fsid = 0;
	if (IsClipboardFormatAvailable(CF_HDROP)) {
		return FALSE;
	}
	fsid = RegisterClipboardFormat(CFSTR_FILEDESCRIPTORW);
	if (IsClipboardFormatAvailable(fsid)) {
		return TRUE;
	}
	return FALSE;
}

BOOL wf_cliprdr_init(wfClipboard *clipboard, CliprdrClientContext *cliprdr)
{
	if (!clipboard || !cliprdr)
		return FALSE;

	clipboard->context = cliprdr;
	clipboard->sync = FALSE;
	clipboard->map_capacity = 32;
	clipboard->map_size = 0;
	clipboard->hUser32 = LoadLibraryA("user32.dll");
	clipboard->data_obj = NULL;
	clipboard->copied = FALSE;
	InitializeSRWLock(&clipboard->format_map_lock);
	InitializeSRWLock(&clipboard->format_data_lock);
	clipboard->format_data_pending = FALSE;

	if (clipboard->hUser32)
	{
		clipboard->AddClipboardFormatListener = (fnAddClipboardFormatListener)GetProcAddress(
			clipboard->hUser32, "AddClipboardFormatListener");
		clipboard->RemoveClipboardFormatListener = (fnRemoveClipboardFormatListener)GetProcAddress(
			clipboard->hUser32, "RemoveClipboardFormatListener");
		clipboard->GetUpdatedClipboardFormats = (fnGetUpdatedClipboardFormats)GetProcAddress(
			clipboard->hUser32, "GetUpdatedClipboardFormats");
	}

	if (!(clipboard->hUser32 && clipboard->AddClipboardFormatListener &&
		  clipboard->RemoveClipboardFormatListener && clipboard->GetUpdatedClipboardFormats))
		clipboard->legacyApi = TRUE;

	if (!(clipboard->format_mappings =
			  (formatMapping *)calloc(clipboard->map_capacity, sizeof(formatMapping))))
		goto error;

	if (!(clipboard->formatDataRespEvent = CreateEvent(NULL, TRUE, FALSE, NULL)))
		goto error;
	clipboard->formatDataRespReceived = FALSE;

	if (!(clipboard->data_obj_mutex = CreateMutex(NULL, FALSE, "data_obj_mutex")))
		goto error;

	if (!(clipboard->req_fevent = CreateEvent(NULL, TRUE, FALSE, NULL)))
		goto error;
	clipboard->req_f_received = FALSE;

	if (!(clipboard->thread = CreateThread(NULL, 0, cliprdr_thread_func, clipboard, 0, NULL)))
		goto error;

	cliprdr->MonitorReady = wf_cliprdr_monitor_ready;
	cliprdr->ServerCapabilities = wf_cliprdr_server_capabilities;
	cliprdr->ServerFormatList = wf_cliprdr_server_format_list;
	cliprdr->ServerFormatListResponse = wf_cliprdr_server_format_list_response;
	cliprdr->ServerLockClipboardData = wf_cliprdr_server_lock_clipboard_data;
	cliprdr->ServerUnlockClipboardData = wf_cliprdr_server_unlock_clipboard_data;
	cliprdr->ServerFormatDataRequest = wf_cliprdr_server_format_data_request;
	cliprdr->ServerFormatDataResponse = wf_cliprdr_server_format_data_response;
	cliprdr->ServerFileContentsRequest = wf_cliprdr_server_file_contents_request;
	cliprdr->ServerFileContentsResponse = wf_cliprdr_server_file_contents_response;
	cliprdr->Custom = (void *)clipboard;
	return TRUE;
error:
	wf_cliprdr_uninit(clipboard, cliprdr);
	return FALSE;
}

BOOL wf_cliprdr_uninit(wfClipboard *clipboard, CliprdrClientContext *cliprdr)
{
	if (!clipboard || !cliprdr)
		return FALSE;

	clipboard->copied = FALSE;
	cliprdr->Custom = NULL;

	/* discard all contexts in clipboard */
	if (try_open_clipboard(clipboard->hwnd))
	{
		if (is_set_by_instance(clipboard) || is_file_descriptor_from_remote())
		{
			if (!EmptyClipboard())
			{
				DEBUG_CLIPRDR("EmptyClipboard failed with 0x%x", GetLastError());
			}
		}
		if (!CloseClipboard())
		{
			// critical error!!!
		}
	}
	else
	{
		DEBUG_CLIPRDR("OpenClipboard failed with 0x%x", GetLastError());
	}

	if (clipboard->hwnd)
		PostMessage(clipboard->hwnd, WM_QUIT, 0, 0);

	if (clipboard->thread)
	{
		WaitForSingleObject(clipboard->thread, INFINITE);
		CloseHandle(clipboard->thread);
	}

	if (clipboard->data_obj)
	{
		wf_destroy_file_obj(clipboard->data_obj);
		clipboard->data_obj = NULL;
	}

	if (clipboard->formatDataRespEvent)
		CloseHandle(clipboard->formatDataRespEvent);

	if (clipboard->data_obj_mutex)
		CloseHandle(clipboard->data_obj_mutex);

	if (clipboard->req_fevent)
		CloseHandle(clipboard->req_fevent);

	clear_file_array(clipboard);
	wf_cliprdr_forget_served_file_lists(clipboard);
	clear_format_map(clipboard);
	free(clipboard->format_mappings);
	return TRUE;
}

wfClipboard clipboard;

BOOL init_cliprdr(CliprdrClientContext *context)
{
	return wf_cliprdr_init(&clipboard, context);
}

BOOL uninit_cliprdr(CliprdrClientContext *context)
{
	return wf_cliprdr_uninit(&clipboard, context);
}

BOOL empty_cliprdr(CliprdrClientContext *context, UINT32 connID)
{
	wfClipboard *clipboard = NULL;
	if (!context)
	{
		return FALSE;
	}
	if (connID == 0)
	{
		return TRUE;
	}

	clipboard = (wfClipboard *)context->Custom;
	if (!clipboard)
	{
		return FALSE;
	}

	return wf_do_empty_cliprdr(clipboard, connID);
}

BOOL wf_do_empty_cliprdr(wfClipboard *clipboard, UINT32 connID)
{
	if (!clipboard || !clipboard->hwnd)
		return FALSE;

	/* Always queue this operation. Besides releasing ContextSend immediately, this
	 * prevents OpenClipboard from running inside a WM_RENDERFORMAT handler. */
	if (!PostMessage(clipboard->hwnd, WM_CLIPRDR_MESSAGE,
					 OLE_EMPTYCLIPBOARD, (LPARAM)(UINT_PTR)connID))
	{
		DEBUG_CLIPRDR("PostMessage OLE_EMPTYCLIPBOARD failed with 0x%x", GetLastError());
		return FALSE;
	}
	return TRUE;
}

static BOOL wf_release_data_obj_if_same(wfClipboard *clipboard_ctx, IDataObject *expected)
{
	if (WaitForSingleObject(clipboard_ctx->data_obj_mutex, INFINITE) != WAIT_OBJECT_0)
		return FALSE;
	if (clipboard_ctx->data_obj == expected)
	{
		clipboard_ctx->data_obj = NULL;
		wf_destroy_file_obj(expected);
	}
	return ReleaseMutex(clipboard_ctx->data_obj_mutex);
}

static BOOL wf_empty_clipboard_on_sta(wfClipboard *clipboard_ctx, IDataObject *instance)
{
	HRESULT current = S_OK;
	DWORD clipboard_sequence = GetClipboardSequenceNumber();
	BOOL close_succeeded;
	BOOL result = TRUE;

	if (instance)
	{
		current = OleIsCurrentClipboard(instance);
		if (current != S_OK)
		{
			if (current != S_FALSE)
			{
				DEBUG_CLIPRDR("OleIsCurrentClipboard failed with 0x%x", current);
				result = FALSE;
			}
			else if (!wf_release_data_obj_if_same(clipboard_ctx, instance))
				result = FALSE;
			IDataObject_Release(instance);
			return result;
		}
	}

	/* Clipboard calls can synchronously dispatch messages to another STA. */
	if (!try_open_clipboard(clipboard_ctx->hwnd))
	{
		DEBUG_CLIPRDR("OpenClipboard failed with 0x%x", GetLastError());
		if (instance)
			IDataObject_Release(instance);
		return FALSE;
	}

	/* OpenClipboard stabilizes the contents; do not clear if they changed while opening. */
	if (clipboard_sequence == GetClipboardSequenceNumber() &&
		(instance || is_file_descriptor_from_remote()) && !EmptyClipboard())
	{
		DEBUG_CLIPRDR("EmptyClipboard failed with 0x%x", GetLastError());
		result = FALSE;
	}

	close_succeeded = CloseClipboard();
	if (!close_succeeded)
		DEBUG_CLIPRDR("CloseClipboard failed with 0x%x", GetLastError());
	if (instance)
	{
		if (result && !wf_release_data_obj_if_same(clipboard_ctx, instance))
			result = FALSE;
		IDataObject_Release(instance);
	}

	return close_succeeded && result;
}

static BOOL wf_empty_cliprdr_on_sta(wfClipboard *clipboard_ctx, UINT32 connID)
{
	CliprdrDataObject *instance;

	if (!clipboard_ctx)
		return FALSE;
	if (WaitForSingleObject(clipboard_ctx->data_obj_mutex, INFINITE) != WAIT_OBJECT_0)
		return FALSE;

	instance = (CliprdrDataObject *)clipboard_ctx->data_obj;
	/* Without a tracked object, continue so stale remote file formats can still be cleared. */
	if (connID != 0 && instance && instance->m_connID != connID)
		return ReleaseMutex(clipboard_ctx->data_obj_mutex);

	clipboard_ctx->copied = FALSE;
	if (instance)
		IDataObject_AddRef((IDataObject *)instance);
	if (!ReleaseMutex(clipboard_ctx->data_obj_mutex))
	{
		if (instance)
			IDataObject_Release((IDataObject *)instance);
		return FALSE;
	}
	return wf_empty_clipboard_on_sta(clipboard_ctx, (IDataObject *)instance);
}
