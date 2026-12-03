Red [Title: "CLI check"]
print ["args:" mold system/options/args mold system/script/args]
name: ask "Name? "
print ["Hello" name]
out: copy ""
code: call/shell/output "echo from-shell; exit 3" out
print ["call:" code mold out]
err: copy ""
call/error "ls /nonexistent-dir-xyz" err
print ["stderr captured:" not empty? err]
piped: copy ""
call/input/output "tr a-z A-Z" "pipe me" piped
print ["pipe:" mold piped]
data: #[name: "Red" tags: ["a" "b"] n: 42 pi: 3.14 ok: true nothing: none]
save %cli-test.json data
back: load %cli-test.json
print ["json round trip:" back/name back/n back/pi mold back/tags back/ok]
print ["json text:" mold read %cli-test.json]
write %cli-test.csv to-csv [[1 "two" 3.0] [4 "fi,ve" 6]]
print ["csv:" mold load-csv read %cli-test.csv]
write/lines %cli-lines.txt ["one" "two" "three"]
print ["lines:" mold read/lines %cli-lines.txt length? read %cli-lines.txt]
write/append %cli-lines.txt "four^/"
print ["appended:" last read/lines %cli-lines.txt exists? %cli-lines.txt size? %cli-lines.txt]
make-dir %cli-dir
print ["dir:" dir? %cli-dir/ mold read %cli-dir/]
delete %cli-test.json delete %cli-test.csv delete %cli-lines.txt delete %cli-dir/
print ["cleaned:" not exists? %cli-test.json]
print ["checksum:" mold checksum "hello" 'sha256]
print ["base64:" enbase "hello" mold debase "aGVsbG8="]
print ["gzip:" to string! decompress compress "hello hello hello" 'gzip 'gzip]
print ["env:" string? get-env "HOME"]
quit/return 7
