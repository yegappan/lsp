vim9script
# Unit tests for Vim Language Server Protocol (LSP) golang client

source common.vim

var lspServers = [{
      filetype: ['go'],
      path: exepath('gopls'),
      args: ['serve'],
      initializationOptions: {
        analyses: {
          unusedparams: true,
          unusedwrite: true,
          useany: true,
        },
        staticcheck: true
      }
  }]
call LspAddServer(lspServers)
echomsg systemlist($'{lspServers[0].path} version')

# Test for :LspCodeAction applying a quickfix to a call that is followed by
# more code on the same line.  gopls looks for the call that encloses the
# request range, so the range must not run past the call.
def g:Test_LspCodeAction_DeclareMissingMethod()
  :silent! edit XcodeactionStub.go
  sleep 200m
  var lines =<< trim END
    package main

    type T struct{}

    func (t T) Run() error {
    	if err := t.missing(); err != nil {
    		return err
    	}
    	return nil
    }

    func main() {}
  END
  setline(1, lines)
  g:WaitForServerFileLoad(1)
  cursor(6, 14)
  :LspCodeAction Declare missing method
  var stubLine = 0
  for _ in range(50)
    stubLine = search('^func (t T) missing() any {$', 'nw')
    if stubLine > 0
      break
    endif
    sleep 100m
  endfor
  assert_notequal(0, stubLine)
  :%bw!
enddef

# Test for :LspGotoDefinition, :LspGotoDeclaration, etc.
# This test also tests that multiple locations will be
# shown in a list or popup
def g:Test_LspGoto()
  :silent! edit Xtest.go
  var bnr = bufnr()

  sleep 200m

  var lines =<< trim END
    package main

    type A/*goto implementation*/ interface {
            Hello()
    }

    type B struct{}

    func (b *B) Hello() {}

    type C struct{}

    func (c *C) Hello() {}

    func main() {
    }
  END

  setline(1, lines)
  :redraw!
  g:WaitForServerFileLoad(0)

  cursor(9, 10)
  :LspGotoDefinition
  assert_equal([7, 6], [line('.'), col('.')])
  exe "normal! \<C-t>"
  assert_equal([9, 10], [line('.'), col('.')])

  cursor(9, 13)
  :LspGotoImpl
  assert_equal([4, 9], [line('.'), col('.')])

  cursor(13, 13)
  :LspGotoImpl
  assert_equal([4, 9], [line('.'), col('.')])

  # Two implementions needs to be shown in a location list
  cursor(4, 9)
  assert_equal('', execute('LspGotoImpl'))
  sleep 200m
  var loclist: list<dict<any>> = getloclist(0)
  assert_equal('quickfix', getwinvar(winnr('$'), '&buftype'))
  assert_equal(2, loclist->len())
  assert_equal(bnr, loclist[0].bufnr)
  assert_equal([9, 13, ''], [loclist[0].lnum, loclist[0].col, loclist[0].type])
  assert_equal([13, 13, ''], [loclist[1].lnum, loclist[1].col, loclist[1].type])
  lclose

  # Two implementions needs to be shown in a quickfix list
  g:LspOptionsSet({ useQuickfixForLocations: true })
  cursor(4, 9)
  assert_equal('', execute('LspGotoImpl'))
  sleep 200m
  var qfl: list<dict<any>> = getqflist()
  assert_equal('quickfix', getwinvar(winnr('$'), '&buftype'))
  assert_equal(2, qfl->len())
  assert_equal(bnr, qfl[0].bufnr)
  assert_equal([9, 13, ''], [qfl[0].lnum, qfl[0].col, qfl[0].type])
  assert_equal([13, 13, ''], [qfl[1].lnum, qfl[1].col, qfl[1].type])
  cclose
  g:LspOptionsSet({ useQuickfixForLocations: false })

  # Two implementions needs to be peeked in a popup
  cursor(4, 9)
  :LspPeekImpl
  sleep 10m
  var ids = popup_list()
  assert_equal(2, ids->len())
  var filePopupAttrs = ids[0]->popup_getoptions()
  var refPopupAttrs = ids[1]->popup_getoptions()
  assert_match('Xtest', filePopupAttrs.title)
  assert_match('Implementation', refPopupAttrs.title)
  assert_equal(9, line('.', ids[0])) # current line in left panel
  assert_equal(2, line('$', ids[1])) # last line in right panel
  feedkeys("j\<CR>", 'xt')
  assert_equal(13, line('.'))
  assert_equal([], popup_list())
  popup_clear()

  # Jump to the first implementation
  cursor(4, 9)
  assert_equal('', execute(':1LspGotoImpl'))
  assert_equal([9, 13], [line('.'), col('.')])

  # Jump to the second implementation
  cursor(4, 9)
  assert_equal('', execute(':2LspGotoImpl'))
  assert_equal([13, 13], [line('.'), col('.')])
  bw!
enddef

# Test for :LspFold command
def g:Test_LspFold()
  :silent! edit XLspFold1.go
  sleep 200m
  var lines =<< trim END
    package main

    // Some comment
    // Some other comment

    func plus(a int, b int) int {
	return a + b
    }

    func main() {
    }
  END

  setline(1, lines)
  :redraw!
  g:WaitForServerFileLoad(0)

  :LspFold
  sleep 50m
  assert_equal(1, foldlevel(3))
  var r = [0, 0, 1, 1, 0, 1, 1, 0, 0, 0, 0]
  assert_equal(r, range(1, 11)->map((_, v) => foldlevel(v)))
  r = [-1, -1, 3, 3, -1, 6, 6, -1, -1, -1, -1]
  assert_equal(r, range(1, 11)->map((_, v) => foldclosed(v)))
  r = [-1, -1, 4, 4, -1, 7, 7, -1, -1, -1, -1]
  assert_equal(r, range(1, 11)->map((_, v) => foldclosedend(v)))

  v:errmsg = ''
  bw!
enddef

# Test for :LspFixAll
# TODO: Manually running this test passes.  Need to debug why this fails.
def g:DISABLED_Test_LspFixAll()
  :silent! edit XLspFixAll.go
  sleep 200m
  var lines =<< trim END
    package main

    import "fmt"

    func main() {
        m := map[string]int{"a": 1, "b": 2}
        for _ = range m { // Unused loop variable
            fmt.Println("Iterating")
        }
    }
  END
  setline(1, lines)
  g:WaitForServerFileLoad(0)
  redraw!
  :LspFixAll
  g:WaitForAssert(() => assert_equal('    for range m { // Unused loop variable', getline(7)))
  bw!
enddef

# Test for :LspOrganizeImports
# Writes a Go file containing two separate import statements in reverse
# alphabetical order.  :LspOrganizeImports (gopls source.organizeImports)
# should merge them into one grouped import block sorted alphabetically.
def g:Test_LspOrganizeImports()
  :silent! edit XLspOrganizeImports.go
  sleep 200m
  var lines =<< trim END
    package main

    import "strings"
    import "fmt"

    func main() {
	fmt.Println(strings.ToUpper("hello"))
    }
  END
  setline(1, lines)
  g:WaitForServerFileLoad(0)
  redraw!
  :LspOrganizeImports
  # gopls merges the two separate import declarations into one grouped block
  # and sorts them alphabetically: "fmt" before "strings".
  g:WaitForAssert(() => assert_equal('import (', getline(3)))
  var expected =<< trim END
  import (
	"fmt"
	"strings"
  )
  END
  assert_equal(expected, getline(3, 6))
  bw!
enddef

# Start the gopls language server.  Returns true on success and false on
# failure.
def g:StartLangServer(): bool
  return g:StartLangServerWithFile('Xtest.go')
enddef

# vim: tabstop=8 shiftwidth=2 softtabstop=2 noexpandtab
