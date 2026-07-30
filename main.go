package main

type User struct {
	ID   int64
	Name string
	Age  int64
}

func newUser() *User {
	return &User{
		ID:   1,
		Name: "Gopher",
		Age:  16,
	}
}

func main() {
	user := newUser()
	println(user.Name)
}
