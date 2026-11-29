function myFunction() {
  const password = document.getElementById("passwordlogim");
  password.type = password.type === "password" ? "text" : "password";
}

function check() {
  const username = document.getElementById("username").value.trim();
  const password = document.getElementById("passwordlogim").value.trim();
  const tip = document.getElementById("tip");

  if (username === "" || password === "") {
    tip.style.display = "block";
    return false;
  }
  return true;
}

document.getElementById("showpass").addEventListener("click", myFunction);
document.querySelector("form").addEventListener("submit", event => {
  if (!check()) event.preventDefault();
});
