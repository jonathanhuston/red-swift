Red []
#macro square: func [n][n * n]
print square 7
#macro [quote twice set v skip] func [s e][reduce [v v]]
probe [twice 5]
#if config/OS = (quote macOS) [print "mac"]
