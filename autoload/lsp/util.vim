vim9script

# Display an info message
export def InfoMsg(msg: string)
  :echohl Question
  :echomsg $'Info: {msg}'
  :echohl None
enddef

# Display a warning message
export def WarnMsg(msg: string)
  :echohl WarningMsg
  :echomsg $'Warn: {msg}'
  :echohl None
enddef

# Display an error message
export def ErrMsg(msg: string)
  :echohl Error
  :echomsg $'Error: {msg}'
  :echohl None
enddef

# Lsp server trace log directory
var lsp_log_dir: string

if has('unix')
  # Try /tmp first
  if isdirectory('/tmp') && filewritable('/tmp') == 2
    lsp_log_dir = '/tmp'
  # Fallback to $TMPDIR
  elseif exists('$TMPDIR') && isdirectory($TMPDIR) &&
						filewritable($TMPDIR) == 2
    lsp_log_dir = $TMPDIR
  else
    # Last resort: current directory
    lsp_log_dir = expand('.')
  endif

  # Ensure a trailing slash
  lsp_log_dir = lsp_log_dir->fnamemodify(':p')
else
  # Windows fallback logic
  var win_base = !empty($TEMP) ? $TEMP : $TMP
  lsp_log_dir = (!empty(win_base) ? win_base : 'C:\Temp')->fnamemodify(':p')
endif

# Log a message from the LSP server. stderr is true for logging messages
# from the standard error and false for stdout.
export def TraceLog(fname: string, stderr: bool, msg: string)
  if stderr
    writefile(msg->split("\n"), $'{lsp_log_dir}{fname}', 'a')
  else
    writefile([$'{strftime("%m/%d/%y %T")}: {msg}'], $'{lsp_log_dir}{fname}', 'a')
  endif
enddef

# Empty out the LSP server trace logs
export def ClearTraceLogs(fname: string)
  writefile([], $'{lsp_log_dir}{fname}')
enddef

# Open the LSP server debug messages file.
export def ServerMessagesShow(fname: string)
  var fullname = $'{lsp_log_dir}{fname}'
  if !filereadable(fullname)
    WarnMsg($'File {fullname} is not found')
    return
  endif
  var wid = fullname->bufwinid()
  if wid == -1
    exe $'split {fullname}'
  else
    win_gotoid(wid)
  endif
  setlocal autoread
  setlocal bufhidden=wipe
  setlocal nomodified
  setlocal nomodifiable
enddef

# Parse a LSP Location or LocationLink type and return a List with two items.
# The first item is the DocumentURI and the second item is the Range.
export def LspLocationParse(lsploc: dict<any>): list<any>
  if lsploc->has_key('targetUri')
    # LocationLink
    return [lsploc.targetUri, lsploc.targetSelectionRange]
  else
    # Location
    return [lsploc.uri, lsploc.range]
  endif
enddef

# convert a normal string to a url encoded string
def UriEncode(str: string): string
  var parts: list<string> = []
  for ch in str
    if ch =~# '[A-Za-z0-9-._~:/]'
      parts->add(ch)
    else
      # Get UTF-8 bytes for the character and encode each byte
      var byte_len = strlen(ch)
      for i in range(byte_len)
        var byte = char2nr(strpart(ch, i, 1))
        parts->add(printf('%%%02X', byte))
      endfor
    endif
  endfor
  return parts->join('')
enddef

# convert an url encoded string to a normal string
def UriDecode(str: string): string
  var parts: list<string> = []
  var i: number = 0
  var byte_array: list<number> = []
  var str_len = strlen(str)

  while i < str_len
    # Use byte-level operations since we're dealing with percent-encoded bytes
    var ch = strpart(str, i, 1)
    if ch == '%' && i + 2 < str_len
      var hex = strpart(str, i + 1, 2)
      # Check if the next two characters are valid hex digits
      if hex =~# '^[0-9A-Fa-f]\{2}$'
        byte_array->add(str2nr(hex, 16))
        i += 3
        continue
      endif
    endif

    # If we have accumulated bytes, convert them to a UTF-8 string
    if !byte_array->empty()
      for byte in byte_array
        parts->add(printf('%c', byte))
      endfor
      byte_array = []
    endif

    parts->add(ch)
    i += 1
  endwhile

  # Handle any remaining bytes at the end
  if !byte_array->empty()
    for byte in byte_array
      parts->add(printf('%c', byte))
    endfor
  endif

  return parts->join('')
enddef

# Convert a LSP file URI (file://<absolute_path>) to a Vim file name
export def LspUriToFile(uri: string): string
  # Replace all the %xx numbers (e.g. %20 for space) in the URI to character
  var uri_decoded: string = UriDecode(uri)

  # csharp:/... is a virtual document URI; leave it alone here so callers can
  # materialize it through the server before opening a real buffer.
  if uri_decoded =~# '^csharp:'
    return uri_decoded
  endif

  # File URIs on MS-Windows start with file:///[a-zA-Z]:'
  if uri_decoded =~? '^file:///\a:'
    # MS-Windows URI
    uri_decoded = uri_decoded[8 : ]
    if has("win32unix")
      # Cygwin, C:/path/to/file -> /c/path/to/file
      uri_decoded = uri_decoded->substitute('^\(\a\):',
	'\="/" .. submatch(1)', '')
    else
      uri_decoded = uri_decoded->tr('/', '\')
    endif
  # On GNU/Linux (pattern not end with `:`)
  elseif uri_decoded =~? '^file:///\a'
    uri_decoded = uri_decoded[7 : ]
  endif

  return uri_decoded
enddef

var csharpMetadataCache: dict<string> = {}

# csharp-ls emits virtual document URIs like:
#   csharp:/.../decompiled/RimWorld.Plant.cs
# Those must be materialized with the csharp/metadata request before Vim can
# open them as a regular file.
export def LspUriToRealFile(uri: string, lspserver: dict<any> = {}): string
  var file = LspUriToFile(uri)
  if uri !~# '^csharp:'
    return file
  endif

  if csharpMetadataCache->has_key(uri)
    return csharpMetadataCache[uri]
  endif
  if lspserver->empty()
    return file
  endif

  var response = lspserver.rpc('csharp/metadata',
    {textDocument: {uri: uri}},
    {handleError: false})
  if response->empty() || !response->has_key('result')
    return file
  endif

  var metadata = response.result
  if metadata->type() != v:t_dict || !metadata->has_key('source')
    return file
  endif

  var path = tempname() .. '.cs'
  if writefile(metadata.source->split("\n", true), path) != 0
    return file
  endif

  csharpMetadataCache[uri] = path
  return path
enddef

# Convert a LSP file URI (file://<absolute_path>) to a Vim buffer number.
# If the file is not in a Vim buffer, then adds the buffer.
# Returns 0 on error.
export def LspUriToBufnr(uri: string, lspserver: dict<any> = {}): number
  return LspUriToRealFile(uri, lspserver)->bufadd()
enddef

# Returns if the URI refers to a remote file (e.g. ssh://)
# Credit: vim-lsp plugin
export def LspUriRemote(uri: string): bool
  var normalized_uri = uri->tr('\', '/')
  return normalized_uri =~ '^\w\+::' || normalized_uri =~ '^[a-z][a-z0-9+.-]*://'
enddef

var resolvedUris = {}

# Convert a Vim filename to an LSP URI (file://<absolute_path>)
export def LspFileToUri(fname: string): string
  var fname_full: string = fname->fnamemodify(':p')

  if resolvedUris->has_key(fname_full)
    return resolvedUris[fname_full]
  endif

  var uri: string = fname_full

  if has("win32unix")
    # We're in Cygwin, convert POSIX style paths to Windows style.
    # The substitution is to remove the '^@' escape character from the end of
    # line.
    uri = system($'cygpath -m {uri->shellescape()}')->substitute('^\(\p*\).*$', '\=submatch(1)', "")
  endif

  var on_windows: bool = false
  if uri =~? '^\a:'
    on_windows = true
  endif

  if on_windows
    # MS-Windows
    uri = uri->tr('\', '/')
  endif

  var uri_encoded: string = UriEncode(uri)

  if on_windows
    uri = $'file:///{uri_encoded}'
  else
    uri = $'file://{uri_encoded}'
  endif

  resolvedUris[fname_full] = uri
  return uri
enddef

# Convert a Vim buffer number to an LSP URI (file://<absolute_path>)
export def LspBufnrToUri(bnr: number): string
  return LspFileToUri(bnr->bufname())
enddef

# Returns the byte number of the specified LSP position in buffer "bnr".
# LSP's line and characters are 0-indexed.
# Vim's line and columns are 1-indexed.
# Returns a zero-indexed column.
export def GetLineByteFromPos(bnr: number, pos: dict<number>): number
  var col: number = pos.character
  # When on the first character, we can ignore the difference between byte and
  # character
  if col <= 0
    return col
  endif

  # Need a loaded buffer to read the line and compute the offset
  :silent! bnr->bufload()

  var ltext: string = bnr->getbufline(pos.line + 1)->get(0, '')
  if ltext->empty()
    return col
  endif

  var byteIdx = ltext->byteidxcomp(col)
  if byteIdx != -1
    return byteIdx
  endif

  return col
enddef

# Get the index of the character at [pos.line, pos.character] in buffer "bnr"
# without counting the composing characters.  The LSP server counts composing
# characters as separate characters whereas Vim string indexing ignores the
# composing characters.
export def GetCharIdxWithoutCompChar(bnr: number, pos: dict<number>): number
  var col: number = pos.character
  # When on the first character, nothing to do.
  if col <= 0
    return col
  endif

  # Need a loaded buffer to read the line and compute the offset
  :silent! bnr->bufload()

  var ltext: string = bnr->getbufline(pos.line + 1)->get(0, '')
  if ltext->empty()
    return col
  endif

  # Convert the character index that includes composing characters as separate
  # characters to a byte index and then back to a character index ignoring the
  # composing characters.
  var byteIdx = ltext->byteidxcomp(col)
  if byteIdx != -1
    if byteIdx == ltext->strlen()
      # Byte index points to the byte after the last byte.
      return ltext->strcharlen()
    else
      return ltext->charidx(byteIdx, false)
    endif
  endif

  return col
enddef

# Get the index of the character at [pos.line, pos.character] in buffer "bnr"
# counting the composing characters as separate characters.  The LSP server
# counts composing characters as separate characters whereas Vim string
# indexing ignores the composing characters.
export def GetCharIdxWithCompChar(ltext: string, charIdx: number): number
  # When on the first character, nothing to do.
  if charIdx <= 0 || ltext->empty()
    return charIdx
  endif

  # Convert the character index that doesn't include composing characters as
  # separate characters to a byte index and then back to a character index
  # that includes the composing characters as separate characters
  var byteIdx = ltext->byteidx(charIdx)
  if byteIdx != -1
    if byteIdx == ltext->strlen()
      return ltext->strchars()
    else
      return ltext->charidx(byteIdx, true)
    endif
  endif

  return charIdx
enddef

# push the current location on to the tag stack
export def PushCursorToTagStack()
  settagstack(winnr(), {items: [
			 {
			   bufnr: bufnr(),
			   from: getpos('.'),
			   matchnr: 1,
			   tagname: expand('<cword>')
			 }]}, 't')
enddef

# Jump to the LSP "location".  The "location" contains the file name, line
# number and character number. The user specified window command modifiers
# (e.g. topleft) are in "cmdmods".
export def JumpToLspLocation(location: dict<any>, cmdmods: string,
			    lspserver: dict<any> = {})
  var [uri, range] = LspLocationParse(location)
  var fname = LspUriToRealFile(uri, lspserver)

  # jump to the file and line containing the symbol
  var bnr: number = fname->bufnr()
  if cmdmods->empty()
    if bnr == bufnr()
      # Set the previous cursor location mark. Instead of using setpos(), m' is
      # used so that the current location is added to the jump list.
      :normal m'
    else
      var wid = fname->bufwinid()
      if wid != -1
        wid->win_gotoid()
      else
        if bnr != -1
          # Reuse an existing buffer. If the current buffer has unsaved changes
          # and 'hidden' is not set or if the current buffer is a special
          # buffer, then open the buffer in a new window.
          if (&modified && !&hidden) || &buftype != ''
            exe $'belowright sbuffer {bnr}'
          else
            exe $'buf {bnr}'
          endif
	  # In case 'buflisted' is not yet set for this buffer, set it now
	  setlocal buflisted
        else
          if (&modified && !&hidden) || &buftype != ''
            # if the current buffer has unsaved changes and 'hidden' is not set,
            # or if the current buffer is a special buffer, then open the file
            # in a new window
            exe $'belowright split {fname}'
          else
            exe $'edit {fname}'
          endif
        endif
      endif
    endif
  else
    if bnr == -1
      exe $'{cmdmods} split {fname}'
    else
      # Use "sbuffer" so that the 'switchbuf' option settings are used.
      exe $'{cmdmods} sbuffer {bnr}'
    endif
  endif
  var rstart = range.start
  setcursorcharpos(rstart.line + 1,
		   GetCharIdxWithoutCompChar(bufnr(), rstart) + 1)
  :normal! zv
enddef

# indexof() function is not present in older Vim 9 versions.  So use this
# function.
export def Indexof(list: list<any>, CallbackFn: func(number, any): bool): number
  var ix = 0
  for val in list
    if CallbackFn(ix, val)
      return ix
    endif
    ix += 1
  endfor
  return -1
enddef

# Recursively merge the items of the Dict "src" into the Dict "dst".  If an
# item is a Dict in both "dst" and "src", then the two Dicts are merged.
# Otherwise the item in "src" replaces the item in "dst".  Returns "dst".
export def DeepExtend(dst: dict<any>, src: dict<any>): dict<any>
  for [key, val] in src->items()
    if val->type() == v:t_dict && dst->get(key)->type() == v:t_dict
      DeepExtend(dst[key], val)
    else
      dst[key] = val->deepcopy()
    endif
  endfor
  return dst
enddef

# Find the nearest root directory containing a file or directory name from the
# list of names in "files" starting with the directory "startDir".
# Based on a similar implementation in the vim-lsp plugin.
# Searches upwards starting with the directory "startDir".
# If a file name ends with '/' or '\', then it is a directory name, otherwise
# it is a file name.
# Returns '' if none of the file and directory names in "files" can be found
# in one of the parent directories.
export def FindNearestRootDir(startDir: string, files: list<any>): string
  var foundDirs: dict<bool> = {}

  for file in files
    if file->type() != v:t_string || file->empty()
      continue
    endif
    var isDir = file[-1 : ] == '/' || file[-1 : ] == '\'
    var relPath: string
    if isDir
      relPath = finddir(file, $'{startDir};')
    else
      relPath = findfile(file, $'{startDir};')
    endif
    if relPath->empty()
      continue
    endif
    var rootDir = relPath->fnamemodify(isDir ? ':p:h:h' : ':p:h')
    foundDirs[rootDir] = true
  endfor
  if foundDirs->empty()
    return ''
  endif

  # Sort the directory names by length
  var sortedList: list<string> = foundDirs->keys()->sort((a, b) => {
    return b->len() - a->len()
  })

  # choose the longest matching path (the nearest directory from "startDir")
  return sortedList[0]
enddef

# returns true if rootPath (or its resolved form) matches an ignored path
# in 'workspaceIgnoredPaths' option.
export def IsIgnoredRoot(rootPath: string, ignoredPaths: list<string>): bool
  var rootResolved: string = rootPath->resolve()->fnamemodify(':p')
  for ignored in ignoredPaths
    var globpos: number = ignored->match('[*?[]')
    if globpos != -1
      var patterns: list<string> = [ignored]
      if globpos > 0
        patterns->add($'{ignored[0 : globpos - 1]->resolve()->fnamemodify(':p')}{ignored[globpos : ]}')
      endif
      for pattern in patterns
        var patternRegexp: string = glob2regpat(pattern)
        if rootPath =~ patternRegexp || rootResolved =~ patternRegexp
          return true
        endif
      endfor
    elseif rootPath == ignored || rootResolved == ignored->resolve()->fnamemodify(':p')
      return true
    endif
  endfor
  return false
enddef

# vim: tabstop=8 shiftwidth=2 softtabstop=2 noexpandtab
